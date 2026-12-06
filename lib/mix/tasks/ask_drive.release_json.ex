defmodule Mix.Tasks.AskDrive.ReleaseJson do
  @shortdoc "Writes release.json for the release being built (spec F-1519)"

  @moduledoc """
  Writes `release.json`, attached to each GitHub release and shipped in its ZIP (spec 12.10,
  F-1519): the version, its kind (`stable` / `rc`), the lowest version it can be updated
  from straight (`min_upgrade_from` from `release-requirements.json`, null for none), the
  Elixir it needs (`mix.exs`) and the lowest Erlang/OTP (`min_otp`).

      mix ask_drive.release_json                  # writes ./release.json
      mix ask_drive.release_json --out path.json

  Run by `scripts/release.sh` (and the fallback `.github/workflows/release.yml`). Fails when `release-requirements.json` is wrong
  (an unreadable version, or a lower bound that isn't older than the release).
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [out: :string, requirements: :string])
    Mix.Task.run("loadpaths")

    config = Mix.Project.config()
    requirements = opts[:requirements] || "release-requirements.json"
    out = opts[:out] || "release.json"

    info =
      requirements
      |> File.read!()
      |> Jason.decode!()
      |> then(&build(config[:version], config[:elixir], &1))

    case info do
      {:ok, info} ->
        File.write!(out, Jason.encode_to_iodata!(info, pretty: true))
        Mix.shell().info("#{out}: #{Jason.encode!(info)}")

      {:error, message} ->
        Mix.raise("#{requirements}: #{message}")
    end
  end

  @doc "The contents of `release.json`, or `{:error, message}`."
  def build(version, elixir, requirements) do
    min = requirements["min_upgrade_from"]
    otp = requirements["min_otp"]

    with {:ok, v} <- Version.parse(version),
         :ok <- check_min(min, v),
         :ok <- check_otp(otp) do
      {:ok,
       %{
         "version" => version,
         "channel" => if(v.pre == [], do: "stable", else: "rc"),
         "min_upgrade_from" => min,
         "elixir" => elixir,
         "min_otp" => otp && to_string(otp)
       }}
    else
      :error -> {:error, "mix.exs version #{inspect(version)} is not a version"}
      {:error, _} = error -> error
    end
  end

  defp check_min(nil, _v), do: :ok

  defp check_min(min, v) when is_binary(min) do
    case Version.parse(min) do
      {:ok, m} ->
        if Version.compare(m, v) == :lt,
          do: :ok,
          else: {:error, "min_upgrade_from #{min} must be older than #{v}"}

      :error ->
        {:error, "min_upgrade_from #{inspect(min)} is not a version (X.Y.Z) or null"}
    end
  end

  defp check_min(min, _v),
    do: {:error, "min_upgrade_from #{inspect(min)} is not a string or null"}

  defp check_otp(nil), do: :ok

  defp check_otp(otp) do
    if Regex.match?(~r/^\d+$/, to_string(otp)),
      do: :ok,
      else: {:error, "min_otp #{inspect(otp)} is not a major release such as \"27\""}
  end
end
