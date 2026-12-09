import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/ask_drive start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :ask_drive, AskDriveWeb.Endpoint, server: true
end

config :ask_drive,
  google_client_id: System.get_env("GOOGLE_CLIENT_ID"),
  google_client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
  encryption_key: System.get_env("ASK_DRIVE_ENCRYPTION_KEY"),
  ollama_host: System.get_env("OLLAMA_HOST", "http://localhost:11434")

# Only AskDrive's own variable: a generic PORT in the environment is often meant for another
# web app on the same Mac (Flask's 5000, a server on 80) and must not move AskDrive there.
config :ask_drive, AskDriveWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("ASK_DRIVE_HTTP_PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :ask_drive, AskDriveWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/ask_drive_web/router\.ex$"E,
        ~r"lib/ask_drive_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_path =
    System.get_env("DATABASE_PATH") ||
      Path.expand("ask_drive_prod.db")

  config :ask_drive, AskDrive.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  # The session cookie (who is signed in, admin elevation) is signed with this key, so it must
  # never be a value anyone can read (N-624). Without SECRET_KEY_BASE it is derived from the
  # secret ASK_DRIVE_ENCRYPTION_KEY; the public placeholder is only for a build with neither,
  # and AskDrive.SecretKeyBase refuses to serve with it.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      case System.get_env("ASK_DRIVE_ENCRYPTION_KEY") do
        key when is_binary(key) and key != "" ->
          :crypto.mac(:hmac, :sha512, key, "AskDrive secret_key_base v1") |> Base.encode64()

        _ ->
          "D3faul7S3cr3tK3y8as3ForPr0dBuildOnlyMust0verrideInEnvFile123456789012"
      end

  port = String.to_integer(System.get_env("ASK_DRIVE_HTTP_PORT") || "4000")
  host = System.get_env("PHX_HOST") || "localhost"

  config :ask_drive, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # HTTPS (spec 6.10). On by default: HTTPS on 4443, and HTTP on 4000 redirected to it
  # (served as is for trusted reverse proxies, F-1013). The ports and proxies are set on the
  # admin screen (ssl/listen.json); these variables are only the defaults. ASK_DRIVE_SSL=false
  # serves plain HTTP only. Certificates live in ASK_DRIVE_SSL_DIR (default ./ssl).
  config :ask_drive,
    ssl_enabled: System.get_env("ASK_DRIVE_SSL", "true") not in ["false", "0", "no", "off"],
    https_port: String.to_integer(System.get_env("ASK_DRIVE_HTTPS_PORT") || "4443"),
    http_port: port,
    ssl_dir: System.get_env("ASK_DRIVE_SSL_DIR")

  config :ask_drive, AskDriveWeb.Endpoint,
    url: [host: host, port: port, scheme: "http"],
    http: [
      # Enable IPv6 and bind on all interfaces for LAN network access
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base,
    check_origin: false

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :ask_drive, AskDriveWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :ask_drive, AskDriveWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :ask_drive, AskDrive.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
