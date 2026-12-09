defmodule AskDrive.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @check_secret_key_base? Mix.env() not in [:dev, :test]

  @impl true
  def start(_type, _args) do
    # never serve with a session signing key anyone can know (N-624)
    if @check_secret_key_base?, do: AskDrive.SecretKeyBase.ensure_safe!()

    # HTTPS (spec 6.10): make sure a certificate exists and point the endpoint at it (and at
    # the configured ports, F-1013) before the endpoint starts.
    AskDrive.SSL.configure_endpoint!()

    # Coming back from an RC version (spec 12.9, F-1513, F-1515): check the databases, or swap
    # them for the pre-RC copy, before any repo opens or migrates them
    AskDrive.Updates.DbGuard.run()

    children =
      [
        AskDriveWeb.Telemetry,
        AskDrive.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:ask_drive, :ecto_repos), skip: skip_migrations?()},
        {DNSCluster, query: Application.get_env(:ask_drive, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: AskDrive.PubSub},
        {Oban, Application.fetch_env!(:ask_drive, Oban)},
        # One database per app (spec 6.11): started and migrated before anything serves them
        AskDrive.Apps.Repos,
        # updating from the admin screen (F-1501); after a restart it continues paused batches
        AskDrive.Updates.Server,
        AskDrive.LLM.Semaphore,
        AskDrive.LLM.QuotaLimiter,
        AskDrive.Drive.ServiceAccount,
        # Secure LDAP sign-in caches, in memory (spec F-1311)
        AskDrive.Ldap.Cache,
        # Drive sync authorizations waiting for Google's answer (spec F-352)
        AskDrive.Drive.PendingAuth,
        AskDrive.HealthCheck,
        {Task.Supervisor, name: AskDrive.TaskSupervisor},
        # Let's Encrypt certificate runs (F-1009); the clock asks it to renew at night
        AskDrive.ACME.Renewal,
        AskDrive.Runtime.Mode,
        AskDrive.LLM.OllamaModels,
        # installing Ollama and pandoc from the platform admin screen (F-837, F-839)
        AskDrive.Runtime.ToolInstaller,
        # Start to serve requests, typically the last entry
        AskDriveWeb.Endpoint
      ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: AskDrive.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AskDriveWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
