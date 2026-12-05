defmodule AskDrive.Updates do
  @moduledoc """
  Updating AskDrive from the admin screen (spec 12.8, F-1501–F-1506).

  An update is built while the server keeps serving and the batch keeps running
  (`./app.sh update --yes --build-only`, into a release beside the running one), then the
  server restarts into it: the batch is paused at its next item boundary first and continued
  after the restart (or, if chosen, the restart waits for the batch to finish). The restart is
  the service manager's: the server exits with a non-zero status and launchd / systemd start
  it again, where `./app.sh start` switches to the new release and the migrations run.

  Not a hot code upgrade: releases built with `mix release` carry no upgrade instructions,
  updates change the database schema and native dependencies, and the batch runs for hours in
  one process — Erlang keeps only two versions of a module, so a second reload would kill it.

  Every night (in the night window, before the nightly batch) the latest release is checked
  if switched on, and with automatic updating the update then runs before the batch starts.
  The work is done by `AskDrive.Updates.Server`; this module is its API and the checks.

  Versions may be skipped, except past a release whose `release.json` sets the lowest version
  it can be updated from (spec 12.10): the check then finds the stepping-stone version to
  update to first (`AskDrive.Updates.Plan`), and an update always names its version (a tag).
  """
  use Gettext, backend: AskDriveWeb.Gettext
  require Logger

  alias AskDrive.{Clock, Settings}
  alias AskDrive.Notify.GoogleChat
  alias AskDrive.Runtime.Mode
  alias AskDrive.Updates.{Plan, Server, Snapshot}

  @api "https://api.github.com/repos/kh813/ask-drive"

  @doc "The running version."
  def current_version, do: AskDrive.version()

  # --- The latest release ------------------------------------------------------------------

  @doc """
  The latest release on GitHub: `{:ok, %{version, notes, url, published_at, info_url}}` or
  `{:error, message}`. `info_url` is its `release.json` (nil for an older release without one).
  """
  def fetch_latest do
    case github_get("#{@api}/releases/latest") do
      {:ok, %{status: 200, body: %{"tag_name" => _} = body}} ->
        {:ok, release(body)}

      {:ok, %{status: status}} ->
        {:error,
         gettext("Could not get the latest release from GitHub (HTTP %{status})",
           status: to_string(status)
         )}

      {:error, error} ->
        {:error,
         gettext("Could not connect to GitHub (%{error})", error: Exception.message(error))}
    end
  end

  @doc "The release of `version` (tag `vX.Y.Z`), as `fetch_latest/0` gives it."
  def fetch_release(version) do
    case github_get("#{@api}/releases/tags/v#{normalize(version)}") do
      {:ok, %{status: 200, body: %{"tag_name" => _} = body}} ->
        {:ok, release(body)}

      {:ok, %{status: 404}} ->
        {:error,
         gettext("There is no release v%{version} on GitHub", version: normalize(version))}

      {:ok, %{status: status}} ->
        {:error,
         gettext("Could not get the release from GitHub (HTTP %{status})",
           status: to_string(status)
         )}

      {:error, error} ->
        {:error,
         gettext("Could not connect to GitHub (%{error})", error: Exception.message(error))}
    end
  end

  @doc "The published releases (newest first; drafts left out), to step through (F-1521)."
  def fetch_releases do
    case github_get("#{@api}/releases?per_page=100") do
      {:ok, %{status: 200, body: list}} when is_list(list) ->
        {:ok, for(%{"tag_name" => _} = r <- list, r["draft"] != true, do: release(r))}

      {:ok, %{status: status}} ->
        {:error,
         gettext("Could not get the list of releases from GitHub (HTTP %{status})",
           status: to_string(status)
         )}

      {:error, error} ->
        {:error,
         gettext("Could not connect to GitHub (%{error})", error: Exception.message(error))}
    end
  end

  @doc """
  A release's `release.json` (F-1519): `{:ok, map}`, `{:ok, nil}` for an older release that has
  none (no lower bound), or `{:error, message}` when it is there but can't be read — then
  nothing is updated (F-1520).
  """
  def fetch_info(%{info_url: nil}), do: {:ok, nil}

  def fetch_info(%{info_url: url, version: version}) do
    failed = fn reason ->
      {:error,
       gettext("Could not read release.json of v%{version} (%{reason}), so not updating",
         version: version,
         reason: reason
       )}
    end

    case github_get(url, accept: "application/octet-stream") do
      {:ok, %{status: 200, body: body}} ->
        case decode(body) do
          {:ok, %{} = info} -> {:ok, info}
          _ -> failed.("JSON")
        end

      {:ok, %{status: status}} ->
        failed.("HTTP #{status}")

      {:error, error} ->
        failed.(Exception.message(error))
    end
  end

  defp decode(%{} = body), do: {:ok, body}
  defp decode(body) when is_binary(body), do: Jason.decode(body)
  defp decode(_), do: :error

  defp release(body) do
    info =
      Enum.find(body["assets"] || [], &(&1["name"] == "release.json"))

    %{
      version: normalize(body["tag_name"]),
      notes: body["body"] || "",
      url: body["html_url"],
      published_at: body["published_at"],
      prerelease: body["prerelease"] == true,
      info_url: info && (info["browser_download_url"] || info["url"])
    }
  end

  defp github_get(url, opts \\ []) do
    [
      url: url,
      headers: [{"accept", opts[:accept] || "application/vnd.github+json"}],
      receive_timeout: 10_000,
      retry: false
    ]
    |> Keyword.merge(Application.get_env(:ask_drive, :update_req_options, []))
    |> Req.get()
  end

  # --- The route (spec 12.10) --------------------------------------------------------------

  @doc """
  What updating from `current` towards `target` (a release, as `fetch_latest/0` gives it)
  takes: `{:ok, %{version, next, route, blocked}}` — `next` the version to update to now (the
  target itself, or the first stepping stone), `route` every version on the way, `blocked` nil
  or why no update can start (no route, or this server's Elixir / Erlang is too old) — or
  `{:error, message}` when a `release.json` couldn't be read.
  """
  def plan(target, current \\ current_version()) do
    infos = %{}

    with {:ok, info} <- fetch_info(target) do
      infos = Map.put(infos, target.version, info)

      if Plan.direct?(current, info) do
        {:ok, planned(target.version, [target.version], info, current)}
      else
        with {:ok, releases} <- fetch_releases() do
          # stepping stones are stable releases (RC ones join with spec 12.9)
          stable = for r <- releases, not r.prerelease, into: %{}, do: {r.version, r}
          route_through(target, current, stable, infos)
        end
      end
    end
  end

  defp route_through(target, current, stable, infos) do
    key = {__MODULE__, :infos}
    Process.put(key, infos)

    info_fun = fn version ->
      infos = Process.get(key)

      case Map.fetch(infos, version) do
        {:ok, info} ->
          info

        :error ->
          case fetch_info(Map.get(stable, version, %{version: version, info_url: nil})) do
            {:ok, info} ->
              Process.put(key, Map.put(infos, version, info))
              info

            {:error, message} ->
              throw({:info_failed, message})
          end
      end
    end

    case Plan.route(current, target.version, Map.keys(stable), info_fun) do
      {:ok, [next | _] = route} ->
        {:ok, planned(target.version, route, info_fun.(next), current)}

      {:error, :no_route} ->
        {:ok,
         %{
           version: target.version,
           next: nil,
           route: [],
           blocked:
             gettext(
               "v%{target} can't be updated to from v%{current}, and no release in between can be either. See the release notes of v%{target}.",
               target: target.version,
               current: current
             )
         }}
    end
  catch
    {:info_failed, message} -> {:error, message}
  after
    Process.delete({__MODULE__, :infos})
  end

  defp planned(version, [next | _] = route, next_info, _current) do
    %{version: version, next: next, route: route, blocked: runtime_blocked(next, next_info)}
  end

  @doc false
  def runtime_blocked(version, info, runtime \\ Plan.runtime()) do
    case Plan.runtime_missing(info, runtime) do
      nil ->
        nil

      missing ->
        needs =
          [
            missing[:elixir] && "Elixir #{missing[:elixir]}",
            missing[:otp] && gettext("Erlang/OTP %{otp} or later", otp: missing[:otp])
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(gettext(" and "))

        gettext(
          "v%{version} needs %{needs} (this server: Elixir %{elixir}, Erlang/OTP %{otp}). Update Elixir / Erlang on the server first, as the README describes.",
          version: version,
          needs: needs,
          elixir: runtime.elixir,
          otp: runtime.otp
        )
    end
  end

  @doc """
  Checks the latest release and, when it is newer, what updating to it takes (`plan/2`), and
  — with RC versions taken as candidates (spec F-1509, F-1510) — the latest RC version; keeps
  what was found in the platform settings. `{:ok, latest}` (the release with `next`, `route`,
  `blocked` and `rc` added) or `{:error, message}`.
  """
  def check do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    setting = Settings.platform_setting()

    case fetch_latest() do
      {:ok, latest} ->
        found =
          if newer?(latest.version),
            do: plan(latest),
            else: {:ok, %{next: nil, route: [], blocked: nil}}

        rc = check_rc(setting, latest.version)

        rc_attrs = %{
          update_rc_version: rc && rc.version,
          update_rc_blocked: rc && rc.blocked
        }

        case found do
          {:ok, plan} ->
            save_platform(
              Map.merge(rc_attrs, %{
                update_checked_at: now,
                update_latest_version: latest.version,
                update_next_version: plan.next,
                update_route: Enum.join(plan.route, ","),
                update_blocked: plan.blocked
              })
            )

            {:ok,
             latest
             |> Map.merge(Map.take(plan, [:next, :route, :blocked]))
             |> Map.put(:rc, rc)}

          {:error, message} ->
            save_platform(
              Map.merge(rc_attrs, %{
                update_checked_at: now,
                update_latest_version: latest.version,
                update_next_version: nil,
                update_route: nil,
                update_blocked: message
              })
            )

            {:error, message}
        end

      {:error, message} ->
        save_platform(%{update_checked_at: now})
        {:error, message}
    end
  end

  # the newest RC newer than both the running version and the latest stable one (an RC of a
  # version already released is behind it), when RC versions are taken (F-1510)
  defp check_rc(setting, latest_stable) do
    if setting && setting.update_rc_enabled do
      case fetch_releases() do
        {:ok, releases} ->
          releases
          |> Enum.filter(
            &(&1.prerelease and newer?(&1.version) and newer?(&1.version, latest_stable))
          )
          |> Enum.max_by(& &1.version, &(Plan.compare(&1, &2) != :lt), fn -> nil end)
          |> case do
            nil -> nil
            rc -> Map.put(Map.take(rc, [:version, :notes, :url]), :blocked, rc_problem(rc))
          end

        {:error, message} ->
          Logger.warning("Updates: could not look for RC versions: #{message}")
          nil
      end
    end
  end

  # an RC is only gone to straight (spec 12.10): past its lower bound, update the stable first
  defp rc_problem(rc) do
    current = current_version()

    case fetch_info(rc) do
      {:ok, info} ->
        if Plan.direct?(current, info),
          do: runtime_blocked(rc.version, info),
          else:
            gettext(
              "RC v%{rc} can't be updated to directly from v%{current}. Update to a newer stable version first.",
              rc: rc.version,
              current: current
            )

      {:error, message} ->
        message
    end
  end

  @doc "Whether `version` (default: the running one) is an RC version (spec 12.9)."
  def rc?(version \\ current_version()),
    do: match?({:ok, %{pre: [_ | _]}}, Version.parse(normalize(version)))

  @doc """
  The RC version to update to now (F-1511), or nil: RC versions not taken, none newer, or
  blocked (`rc_blocked/1`).
  """
  def rc_version(setting \\ Settings.platform_setting()) do
    v =
      setting && setting.update_rc_enabled && is_nil(setting.update_rc_blocked) &&
        setting.update_rc_version

    if v && newer?(v), do: v
  end

  @doc "Why the newer RC version can't be updated to, or nil."
  def rc_blocked(%{} = setting) do
    v = setting.update_rc_enabled && setting.update_rc_version
    if v && newer?(v), do: setting.update_rc_blocked
  end

  @doc """
  The copy before the update to go back to (F-1512, F-1513): its manifest, with `"until"`
  (nil on an RC) added, when it is of an older version than the running one and its days
  aren't over, else nil.
  """
  def rollback_target(now \\ DateTime.utc_now(), running \\ current_version()) do
    with %{"version" => v} = manifest <- Snapshot.manifest(),
         :lt <- Plan.compare(v, running),
         until = Snapshot.expires_at(manifest, running),
         true <- is_nil(until) or DateTime.compare(until, now) == :gt do
      Map.put(manifest, "until", until && DateTime.to_iso8601(until))
    else
      _ -> nil
    end
  end

  @doc """
  Whether the nightly automatic update leaves `version` alone (F-1513): gone back from it (or
  from a newer one) — a newer version it takes again.
  """
  def skipped?(version, setting) do
    skip = setting && Map.get(setting, :update_skip_version)
    is_binary(version) and is_binary(skip) and not newer?(version, skip)
  end

  @doc """
  What tonight's automatic update does with what `check/0` found (spec F-1504, F-1516):
  `:none`, `{:start, opts}` or `{:notice, found}`. A newer stable version comes first — also on
  an RC, whatever the RC setting; an RC is only gone to from an RC (never from a stable
  version), with RC versions taken; never back to an older stable version, nor again to a
  version gone back from (`skipped?/2`).
  """
  def nightly_action(found, setting, current \\ current_version()) do
    rc = found[:rc]

    cond do
      not setting.update_auto_apply ->
        :none

      is_binary(found[:next]) and is_nil(found[:blocked]) and
          not skipped?(found[:version], setting) ->
        {:start, to: found.next, final: found.version, route: found[:route] || []}

      is_binary(found[:blocked]) and not skipped?(found[:version], setting) ->
        {:notice, found}

      rc?(current) and setting.update_rc_enabled and is_map(rc) and is_nil(rc.blocked) and
          not skipped?(rc.version, setting) ->
        {:start, to: rc.version, final: nil, route: [rc.version]}

      true ->
        :none
    end
  end

  @doc "Whether `version` is newer than `than` (the running version)."
  def newer?(version, than \\ current_version()) do
    with {:ok, v} <- Version.parse(normalize(version)),
         {:ok, t} <- Version.parse(normalize(than)) do
      Version.compare(v, t) == :gt
    else
      _ -> false
    end
  end

  @doc "The newer version the last check found, or nil."
  def available_version(setting \\ Settings.platform_setting()) do
    v = setting && setting.update_latest_version
    if v && newer?(v), do: v
  end

  @doc """
  The version an update goes to now (the latest, or the stepping stone on the way to it,
  F-1521), or nil: nothing newer, not checked by this version yet, or blocked (`blocked/1`).
  """
  def next_version(setting \\ Settings.platform_setting()) do
    v = setting && is_nil(setting.update_blocked) && setting.update_next_version
    if v && newer?(v), do: v
  end

  @doc "Why no update can start (F-1520, F-1522, F-1523), when a newer version is out."
  def blocked(setting \\ Settings.platform_setting()) do
    if available_version(setting), do: setting.update_blocked
  end

  @doc "The versions on the way to the latest, when it takes more than one step."
  def route(setting \\ Settings.platform_setting()) do
    case setting && setting.update_route do
      route when is_binary(route) and route != "" ->
        route |> String.split(",") |> Enum.filter(&newer?/1)

      _ ->
        []
    end
  end

  defp normalize(version), do: version |> to_string() |> String.trim() |> String.trim_leading("v")

  # --- Every night -------------------------------------------------------------------------

  @doc """
  Whether tonight's check is due at `now` (local): switched on, in the night window, and not
  checked since the window opened.
  """
  def nightly_check_due?(setting, now \\ Clock.local_now()) do
    setting != nil and (setting.update_check_enabled or setting.update_auto_apply) and
      Mode.calculate_current_mode(now) == :night_batch and
      (is_nil(setting.update_checked_at) or
         DateTime.compare(setting.update_checked_at, Mode.night_window_start_utc(now)) == :lt)
  end

  @doc """
  Called by the clock every minute, before the nightly batch: checks once a night, and with
  automatic updating starts the update — the nightly batch then waits for it (it doesn't
  start while an update is under way).
  """
  def maybe_nightly(now \\ Clock.local_now()) do
    # the copy before the last update, once its days are over (F-1512)
    Snapshot.expire()
    setting = Settings.platform_setting()

    if nightly_check_due?(setting, now) and not busy?() do
      case check() do
        {:ok, found} ->
          case nightly_action(found, setting) do
            :none ->
              :ok

            {:notice, found} ->
              Logger.warning("Updates: v#{found.version} found tonight but #{found.blocked}")
              GoogleChat.send_async(blocked_notice(found))

            {:start, opts} ->
              # one step a night (F-1524): after the restart the next check is tomorrow's
              Logger.info("Updates: v#{opts[:to]} found tonight; updating by itself")
              start([by: "自動アップデート", wait: :boundary] ++ opts)
          end

        {:error, message} ->
          Logger.warning("Updates: nightly check failed: #{message}")
      end
    end

    :ok
  rescue
    e -> Logger.error("Updates: nightly check crashed: #{Exception.message(e)}")
  end

  @doc false
  def blocked_notice(found) do
    """
    ⚠️ *AskDrive の自動アップデートを行いませんでした（要確認）*
    新しいバージョン v#{found.version} がありますが、#{found.blocked}
    稼働中: v#{current_version()}
    サーバー: #{GoogleChat.host()}
    """
    |> String.trim()
  end

  # --- The update ----------------------------------------------------------------------------

  @doc """
  Starts updating. `by:` who (shown and logged), `wait:` `:boundary` (pause the batch at its
  next item and continue it after the restart) or `:batch_end` (restart once no batch runs),
  `to:` the version to update to (passed to `./app.sh update --ver`), `final:` and `route:`
  the latest version and the steps to it when `to:` is a stepping stone (F-1521, F-1524).
  """
  def start(opts), do: Server.start_update(opts)

  @doc "The update in progress (or the last one): phase, versions, log, message."
  def status, do: Server.status()

  @doc "Restarts now, without waiting for the batch any longer."
  def restart_now, do: Server.restart_now()

  @doc "Cancels the build (nothing has changed in the running server yet)."
  def cancel, do: Server.cancel()

  @doc "Whether an update is being built or about to restart."
  def busy?,
    do:
      :persistent_term.get({__MODULE__, :phase}, :idle) in [
        :building,
        :waiting_batch,
        :waiting_batch_end,
        :restarting
      ]

  @doc """
  Whether the update is built and the server is about to restart: no batch starts now
  (it would only be paused again).
  """
  def restart_pending?,
    do: :persistent_term.get({__MODULE__, :phase}, :idle) in [:waiting_batch, :restarting]

  @doc false
  def put_phase(phase), do: :persistent_term.put({__MODULE__, :phase}, phase)

  @doc false
  def save_platform(attrs) do
    # get_setting! creates the row if there is none yet (a fresh install)
    AskDrive.Apps.platform(fn ->
      Settings.get_setting!() |> Ecto.Changeset.change(attrs) |> AskDrive.Repo.update()
    end)
  end
end
