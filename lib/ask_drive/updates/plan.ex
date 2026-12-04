defmodule AskDrive.Updates.Plan do
  @moduledoc """
  The lowest version a release can be updated from (spec 12.10, F-1519–F-1525), without
  talking to GitHub: whether the running version may go straight to a release, the route of
  stepping-stone versions when it may not, and whether this server's Elixir / Erlang can build
  the release.

  Skipping versions is allowed (pending migrations all run, oldest first). Only a release that
  breaks when versions are skipped sets `min_upgrade_from` in its `release.json`; an older
  release without that file has no lower bound.
  """

  @doc """
  Whether `current` may be updated straight to a release whose `release.json` is `info`
  (nil: an older release without one, so no lower bound).
  """
  def direct?(current, info) do
    case info && info["min_upgrade_from"] do
      min when is_binary(min) and min != "" -> compare(current, min) != :lt
      _ -> true
    end
  end

  @doc """
  The route from `current` to `target`: `{:ok, [hop, ..., target]}` or `{:error, :no_route}`.

  `versions` are the releases to step through (newer than `current`, older than `target`; the
  caller picks the kind: stable only for now), and `info_fun.(version)` gives a release's
  `release.json` (or nil), asked for lazily and only as needed. Each hop is the newest release
  the version before it may go straight to (F-1521).
  """
  def route(current, target, versions, info_fun) do
    if direct?(current, info_fun.(target)) do
      {:ok, [target]}
    else
      candidates =
        versions
        |> Enum.filter(&(compare(&1, current) == :gt and compare(&1, target) == :lt))
        |> Enum.uniq()
        |> Enum.sort(&(compare(&1, &2) != :lt))

      case Enum.find(candidates, &direct?(current, info_fun.(&1))) do
        nil ->
          {:error, :no_route}

        hop ->
          with {:ok, rest} <- route(hop, target, versions, info_fun), do: {:ok, [hop | rest]}
      end
    end
  end

  @doc """
  What this server lacks to build a release (F-1523): nil, or `%{elixir: req, otp: min}` with
  only what is missing. `runtime` is `%{elixir: "1.19.5", otp: "28"}` (default: this VM).
  """
  def runtime_missing(info, runtime \\ runtime())

  def runtime_missing(nil, _runtime), do: nil

  def runtime_missing(info, runtime) do
    elixir = info["elixir"]
    otp = info["min_otp"]

    missing =
      %{}
      |> then(fn m ->
        if is_binary(elixir) and not elixir_ok?(runtime.elixir, elixir),
          do: Map.put(m, :elixir, elixir),
          else: m
      end)
      |> then(fn m ->
        if otp && otp_major(runtime.otp) < otp_major(otp), do: Map.put(m, :otp, otp), else: m
      end)

    if missing == %{}, do: nil, else: missing
  end

  @doc "This VM's Elixir and Erlang/OTP versions."
  def runtime, do: %{elixir: System.version(), otp: to_string(:erlang.system_info(:otp_release))}

  defp elixir_ok?(version, requirement) do
    Version.match?(version, requirement)
  rescue
    # a requirement this version can't read: let the build decide
    _ -> true
  end

  defp otp_major(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> 0
    end
  end

  @doc "Compares two versions (with or without a leading v); unreadable ones sort lowest."
  def compare(a, b) do
    case {parse(a), parse(b)} do
      {{:ok, a}, {:ok, b}} -> Version.compare(a, b)
      {{:ok, _}, :error} -> :gt
      {:error, {:ok, _}} -> :lt
      _ -> :eq
    end
  end

  defp parse(v),
    do: v |> to_string() |> String.trim() |> String.trim_leading("v") |> Version.parse()
end
