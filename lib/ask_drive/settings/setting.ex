defmodule AskDrive.Settings.Setting do
  use Ecto.Schema
  import Ecto.Changeset

  alias AskDrive.Drive.ServiceAccount
  alias AskDrive.Drive.Url
  alias AskDrive.Encrypted.Binary

  @generation_providers ~w(ollama lmstudio gemini vertex anthropic openai)
  @embedding_providers ~w(ollama lmstudio gemini openai)
  @drive_auth_modes ~w(oauth service_account)
  # how the chat summary answers (spec F-432); prompts and length budgets: AskDrive.ChatSummary
  @chat_answer_styles ~w(concise conversational detailed plain)

  @api_key_fields [:openai_api_key, :anthropic_api_key, :gemini_api_key, :vertex_api_key]
  @base_url_fields [
    :ollama_host,
    :lmstudio_base_url,
    :openai_base_url,
    :anthropic_base_url,
    :gemini_base_url
  ]

  schema "settings" do
    field :drive_folder_id, :string
    field :drive_folder_name, :string
    field :batch_start_hour, :integer, default: 0
    field :batch_end_hour, :integer, default: 7
    # Cut-off for a running batch (spec F-339); batch_end_hour only bounds the start
    field :batch_deadline_hour, :integer, default: 8
    field :batch_model, :string, default: "qwen3:4b"
    field :embed_model, :string, default: "bge-m3"
    field :batch_num_ctx, :integer, default: 4096
    # Legacy: was (mis)used as the Tier 1 cut-off; superseded by tier1_threshold
    field :similarity_threshold, :float, default: 0.65
    # Tier 1 (pre-generated QA) cosine-similarity cut-off, spec 6.4.1
    field :tier1_threshold, :float, default: 0.9
    field :serve_stale_qa, :boolean, default: false
    field :daytime_llm_enabled, :boolean, default: false
    field :chat_summary_enabled, :boolean, default: true
    # Nightly batch generation: "local" (llm_provider / batch_model) or "cloud"
    # (cloud_llm_provider / cloud_llm_model) — spec F-821
    field :batch_llm_mode, :string, default: "local"
    field :cloud_llm_provider, :string, default: "gemini"
    field :cloud_llm_model, :string
    # nil = same as llm_provider / batch_model (spec F-415)
    field :chat_summary_provider, :string
    field :chat_summary_model, :string
    field :chat_answer_style, :string, default: "concise"
    field :allowed_domain, :string
    # first-access web setup (spec 6.12); set by AskDrive.Setup, not cast from forms
    field :setup_completed_at, :utc_datetime
    field :google_client_id, :string
    # Google login (OAuth) on/off (spec F-1310); Drive sync's OAuth is not affected
    field :oauth_login_enabled, :boolean, default: false
    field :google_client_secret, Binary, redact: true
    # this desk's own OAuth client for Drive sync (F-346); blank = the platform's
    field :drive_oauth_client_id, :string
    field :drive_oauth_client_secret, Binary, redact: true
    field :maintenance_mode, :boolean, default: false
    # the nightly batch starts by itself (F-344); off while a new desk is being set up
    field :auto_batch_enabled, :boolean, default: true
    # updating from the admin screen (F-1501, platform row): check every night, and update by
    # itself when a new version is out; what the last check and update found
    field :update_check_enabled, :boolean, default: true
    field :update_auto_apply, :boolean, default: false
    field :update_checked_at, :utc_datetime
    field :update_latest_version, :string
    field :update_last_result, :string
    # what the last check found to update to now (the latest or a stepping stone, F-1521),
    # the route to the latest ("0.2.8,0.2.10") and why no update can start (F-1520, F-1523)
    field :update_next_version, :string
    field :update_route, :string
    field :update_blocked, :string
    # test (RC) versions (spec 12.9): taking them as candidates (F-1509), the latest RC the
    # last check found and why it can't be updated to, the changes to redo after the database
    # went back to the pre-RC copy (F-1518, JSON)
    field :update_rc_enabled, :boolean, default: false
    field :update_rc_version, :string
    field :update_rc_blocked, :string
    field :update_redo, :string
    # the version gone back from (F-1513): not taken again by the nightly automatic update
    field :update_skip_version, :string
    # Google Chat incoming webhook for update notices (F-1507); a secret (key and token)
    field :google_chat_webhook_url, Binary, redact: true
    field :maintenance_message, :string

    # --- Let's Encrypt (spec F-1009 / F-1010, platform row) ---
    # Saved through Settings.update_acme/2; the last run's result is set by
    # AskDrive.ACME.Renewal, never cast from forms.
    field :acme_enabled, :boolean, default: false
    field :acme_hostname, :string
    field :acme_dns_zone, :string
    field :acme_email, :string
    field :acme_staging, :boolean, default: false
    field :valuedomain_api_key, Binary, redact: true
    field :acme_checked_at, :utc_datetime
    field :acme_last_ok, :boolean
    field :acme_last_result, :string

    # --- Drive sync authentication (spec 6.1, F-110) ---
    # "service_account" needs no browser OAuth round-trip, so it sidesteps Google's
    # redirect_uri/private-IP/.local restrictions entirely for the sync-only account.
    field :drive_auth_mode, :string, default: "oauth"
    field :drive_service_account_json, Binary, redact: true
    # Domain-wide delegation: act as this Workspace user instead of the service account
    # itself, so org-only shared drives are readable (spec F-121).
    field :drive_impersonate_email, :string

    # Login required (spec F-1308); nil = not chosen yet (POC default). Set with
    # Settings.set_auth_required/1, never cast from forms.
    field :auth_required, :boolean

    # --- Sign-in with Google Secure LDAP (spec 6.13), platform-wide ---
    # Saved through Settings.update_ldap/2 (uploads + validation), not the general form.
    field :ldap_enabled, :boolean, default: false
    field :ldap_host, :string
    field :ldap_port, :integer
    field :ldap_base_dn, :string
    field :ldap_client_cert, Binary
    field :ldap_client_key, Binary, redact: true
    field :ldap_ca_cert, :string
    field :ldap_bind_dn, :string
    field :ldap_bind_password, Binary, redact: true
    # the directory's users fetched for completing e-mail fields (spec F-1313), written by
    # AskDrive.Ldap.Directory only
    field :ldap_directory_checked_at, :utc_datetime
    field :ldap_directory_synced_at, :utc_datetime
    field :ldap_directory_error, :string
    field :ldap_directory_fingerprint, :string

    # --- Administrator elevation (spec 6.2.1.1) ---
    # how long Platform Admin / a desk's admin screen stays open after confirming identity
    field :admin_session_minutes, :integer, default: 30

    # --- App Access Password (spec 6.11 F-1112) ---
    field :access_password_hash, :string, redact: true
    field :access_password_enabled, :boolean, default: false

    # --- LLM providers (spec 6.2.2) ---
    field :llm_provider, :string, default: "ollama"
    field :embed_provider, :string, default: "ollama"
    field :embedding_dim, :integer, default: 1024
    field :llm_max_tokens, :integer, default: 4096
    # chunks the nightly batch generates at once on a cloud API (F-841); the desks using the
    # same API key (or Vertex project) share them
    field :cloud_generation_concurrency, :integer, default: 4
    field :llm_temperature, :float

    # --- Provider endpoints and credentials (spec 6.2.2.1) ---
    field :ollama_host, :string
    field :lmstudio_base_url, :string
    field :openai_api_key, Binary, redact: true
    field :openai_base_url, :string
    field :anthropic_api_key, Binary, redact: true
    field :anthropic_base_url, :string
    field :gemini_api_key, Binary, redact: true
    field :gemini_base_url, :string
    # Google Agent Platform (formerly Vertex AI) with an API key (spec F-835); the endpoint
    # follows from the project and location (none: the global endpoint)
    field :vertex_api_key, Binary, redact: true
    field :vertex_project, :string
    field :vertex_location, :string

    timestamps(type: :utc_datetime)
  end

  @doc """
  Provider identifiers accepted for text generation.
  """
  def generation_providers, do: @generation_providers

  @doc """
  Provider identifiers accepted for embedding. Claude has no embedding endpoint (F-803).
  """
  def embedding_providers, do: @embedding_providers

  @doc """
  Fields holding provider API keys.
  """
  def api_key_fields, do: @api_key_fields

  @doc """
  Every encrypted secret. A blank submission for these keeps the stored value, so the form
  never has to echo a secret back just to survive a round trip (N-610).
  """
  def secret_fields,
    do: [
      :google_client_secret,
      :drive_oauth_client_secret,
      :google_chat_webhook_url,
      :valuedomain_api_key,
      :drive_service_account_json | @api_key_fields
    ]

  @doc """
  Accepted values for `drive_auth_mode`.
  """
  def drive_auth_modes, do: @drive_auth_modes

  def chat_answer_styles, do: @chat_answer_styles

  @doc """
  Sign-in with LDAP (spec 6.13). Validates the client certificate and key as a pair whenever
  either changes, and requires them (and a base DN, explicit or from the domain) to enable.
  """
  def ldap_changeset(setting, attrs) do
    changeset =
      setting
      |> cast(attrs, [
        :ldap_enabled,
        :ldap_host,
        :ldap_port,
        :ldap_base_dn,
        :ldap_client_cert,
        :ldap_client_key,
        :ldap_ca_cert,
        :ldap_bind_dn,
        :ldap_bind_password
      ])
      |> validate_number(:ldap_port, greater_than: 0, less_than: 65_536)

    cert = get_field(changeset, :ldap_client_cert)
    key = get_field(changeset, :ldap_client_key)

    changeset =
      if (changed?(changeset, :ldap_client_cert) or changed?(changeset, :ldap_client_key)) and
           present?(cert) and present?(key) do
        case AskDrive.SSL.validate_client_pair(cert, key) do
          {:ok, _info} -> changeset
          {:error, messages} -> add_error(changeset, :ldap_client_cert, Enum.join(messages, "／"))
        end
      else
        changeset
      end

    if get_field(changeset, :ldap_enabled) do
      changeset
      |> check_present(
        cert,
        :ldap_client_cert,
        "A client certificate is required to turn this on"
      )
      |> check_present(key, :ldap_client_key, "A private key is required to turn this on")
      |> check_present(
        AskDrive.Ldap.base_dn(apply_changes(changeset)),
        :ldap_base_dn,
        "Enter a base DN or set the organization's Google Workspace domain"
      )
    else
      changeset
    end
  end

  @host_name ~r/^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/

  @doc """
  The Let's Encrypt settings form (spec F-1009): the values only — whether automatic renewal
  is on is switched separately (`acme_enabled_changeset/2`, F-206). The API key is kept when
  left blank. While renewal is on, the host, the zone and the key can't be emptied.
  """
  def acme_changeset(setting, attrs) do
    setting
    |> cast(attrs, [
      :acme_hostname,
      :acme_dns_zone,
      :acme_email,
      :acme_staging,
      :valuedomain_api_key
    ])
    |> update_change(:acme_hostname, &normalize_host/1)
    |> update_change(:acme_dns_zone, &normalize_host/1)
    |> update_change(:acme_email, &String.trim/1)
    |> validate_format(:acme_hostname, @host_name,
      message: "must be a host name (e.g. ask.example.com)"
    )
    |> validate_format(:acme_dns_zone, @host_name,
      message: "must be a domain name (e.g. example.com)"
    )
    |> validate_format(:acme_email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "must be an email address"
    )
    |> validate_acme_zone()
    |> validate_acme_complete()
  end

  @doc "Switches automatic Let's Encrypt renewal on or off; on needs the values saved."
  def acme_enabled_changeset(setting, on?) do
    setting
    |> change(acme_enabled: on?)
    |> validate_acme_complete()
  end

  defp validate_acme_complete(changeset) do
    changeset
    |> then(fn cs ->
      if get_field(cs, :acme_enabled) do
        cs
        |> validate_required([:acme_hostname, :acme_dns_zone],
          message: "must be saved (to turn on automatic renewal)"
        )
        |> check_present(
          get_field(cs, :valuedomain_api_key),
          :valuedomain_api_key,
          "A Value-Domain API key is required to turn this on"
        )
      else
        cs
      end
    end)
  end

  defp normalize_host(nil), do: nil

  defp normalize_host(host),
    do: host |> String.trim() |> String.trim_trailing(".") |> String.downcase()

  # the host must be inside the zone whose records the API changes
  defp validate_acme_zone(changeset) do
    host = get_field(changeset, :acme_hostname)
    zone = get_field(changeset, :acme_dns_zone)

    if present?(host) and present?(zone) and host != zone and
         not String.ends_with?(host, "." <> zone) do
      add_error(changeset, :acme_hostname, "must be a subdomain of the DNS domain (%{zone})",
        zone: zone
      )
    else
      changeset
    end
  end

  # A folder link pasted into the folder field is stored as the folder's ID (spec F-359).
  # Input without a slash is taken as an ID as it is.
  defp normalize_drive_folder(changeset) do
    case get_change(changeset, :drive_folder_id) do
      nil ->
        changeset

      input ->
        input = String.trim(input)
        folder = if String.contains?(input, "/"), do: Url.folder_id(input), else: {:ok, input}

        case folder do
          {:ok, id} ->
            put_change(changeset, :drive_folder_id, id)

          {:error, :not_a_folder} ->
            add_error(
              changeset,
              :drive_folder_id,
              "is a link to a file, not a folder. Open the folder in Google Drive and copy the address bar"
            )

          {:error, _} ->
            add_error(changeset, :drive_folder_id, "has no Google Drive folder ID in it")
        end
    end
  end

  defp check_present(changeset, value, field, message) do
    if present?(value), do: changeset, else: add_error(changeset, field, message)
  end

  defp present?(v), do: is_binary(v) and String.trim(v) != ""

  @doc false
  def changeset(setting, attrs) do
    setting
    |> cast(
      attrs,
      [
        :drive_folder_id,
        :drive_folder_name,
        :google_client_id,
        :google_client_secret,
        :drive_oauth_client_id,
        :drive_oauth_client_secret,
        :oauth_login_enabled,
        :batch_start_hour,
        :batch_end_hour,
        :batch_deadline_hour,
        :batch_model,
        :embed_model,
        :batch_num_ctx,
        :similarity_threshold,
        :tier1_threshold,
        :serve_stale_qa,
        :daytime_llm_enabled,
        :chat_summary_enabled,
        :batch_llm_mode,
        :cloud_llm_provider,
        :cloud_llm_model,
        :chat_summary_provider,
        :chat_summary_model,
        :chat_answer_style,
        :allowed_domain,
        :maintenance_mode,
        :auto_batch_enabled,
        :update_check_enabled,
        :update_auto_apply,
        :update_rc_enabled,
        :google_chat_webhook_url,
        :maintenance_message,
        :drive_auth_mode,
        :drive_service_account_json,
        :drive_impersonate_email,
        :admin_session_minutes,
        :llm_provider,
        :embed_provider,
        :embedding_dim,
        :llm_max_tokens,
        :llm_temperature,
        :cloud_generation_concurrency,
        :vertex_project,
        :vertex_location
      ] ++ @api_key_fields ++ @base_url_fields
    )
    |> normalize_drive_folder()
    |> validate_required([
      :batch_start_hour,
      :batch_end_hour,
      :batch_model,
      :embed_model,
      :batch_num_ctx,
      :similarity_threshold,
      :llm_provider,
      :embed_provider,
      :embedding_dim,
      :chat_answer_style
    ])
    |> validate_number(:batch_start_hour, greater_than_or_equal_to: 0, less_than_or_equal_to: 23)
    |> validate_number(:batch_end_hour, greater_than_or_equal_to: 0, less_than_or_equal_to: 23)
    |> validate_number(:batch_deadline_hour,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 23
    )
    |> validate_number(:tier1_threshold,
      greater_than_or_equal_to: 0.5,
      less_than_or_equal_to: 1.0
    )
    |> validate_number(:similarity_threshold,
      greater_than_or_equal_to: 0.0,
      less_than_or_equal_to: 1.0
    )
    |> validate_number(:batch_num_ctx, greater_than: 512)
    |> validate_number(:cloud_generation_concurrency,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 32
    )
    |> validate_inclusion(:llm_provider, @generation_providers,
      message: "is not a supported provider"
    )
    |> validate_inclusion(:embed_provider, @embedding_providers,
      message: "does not support embeddings (the Claude API has no embedding endpoint)"
    )
    |> validate_number(:embedding_dim, greater_than_or_equal_to: 64, less_than_or_equal_to: 4096)
    |> validate_number(:llm_max_tokens, greater_than: 0, less_than_or_equal_to: 200_000)
    |> validate_number(:llm_temperature,
      greater_than_or_equal_to: 0.0,
      less_than_or_equal_to: 2.0
    )
    |> validate_number(:admin_session_minutes,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 480
    )
    |> validate_inclusion(:drive_auth_mode, @drive_auth_modes,
      message: "is not a supported authentication method"
    )
    |> validate_base_urls()
    |> validate_key_follows_endpoint()
    |> validate_vertex_endpoint()
    |> validate_chat_summary_provider()
    |> validate_inclusion(:chat_answer_style, @chat_answer_styles,
      message: "is not a supported answer style"
    )
    |> update_change(:allowed_domain, &normalize_domain/1)
    |> validate_format(
      :allowed_domain,
      ~r/^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/,
      message: "must be a domain name (e.g. company.com)"
    )
    |> update_change(:google_chat_webhook_url, &(&1 && String.trim(&1)))
    |> validate_format(:google_chat_webhook_url, ~r{^https://chat\.googleapis\.com/\S+$},
      message: "must be a Google Chat webhook URL (https://chat.googleapis.com/...)"
    )
    |> validate_batch_llm_mode()
    |> validate_drive_service_account()
    |> update_change(:drive_impersonate_email, &(&1 && String.trim(&1)))
    |> validate_format(:drive_impersonate_email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "must be an email address"
    )
  end

  defp validate_base_urls(changeset) do
    Enum.reduce(@base_url_fields, changeset, fn field, acc ->
      case get_change(acc, field) do
        nil ->
          acc

        "" ->
          acc

        url ->
          if String.starts_with?(url, ["http://", "https://"]) do
            acc
          else
            add_error(acc, field, "must be a URL starting with http:// or https://")
          end
      end
    end)
  end

  # A cloud provider's API key goes to its endpoint with every request, so a stored key
  # never follows the endpoint to a new address: whoever changes it enters the key again
  # (otherwise anyone allowed into the settings could have the key sent to a server of their
  # own, N-620). Going back to the provider's own endpoint (blank) is always allowed.
  @key_endpoints [
    openai_base_url: :openai_api_key,
    anthropic_base_url: :anthropic_api_key,
    gemini_base_url: :gemini_api_key
  ]

  defp validate_key_follows_endpoint(changeset) do
    Enum.reduce(@key_endpoints, changeset, fn {url_field, key_field}, acc ->
      url = get_change(acc, url_field)

      if is_binary(url) and url != "" and get_change(acc, key_field) == nil do
        add_error(acc, url_field, "enter the API key again when changing the endpoint")
      else
        acc
      end
    end)
  end

  # A provider without its API key is allowed (the key may not be issued yet, spec F-343):
  # the admin screen says it is missing, and the nightly batch skips the run and records why
  # instead of starting one it cannot finish.

  # A service account key is only usable once it actually parses; catching a malformed
  # paste here (missing client_email/private_key, broken JSON) beats discovering it during
  # the nightly sync, hours after anyone was watching (spec 10 章).
  defp validate_drive_service_account(changeset) do
    json = get_field(changeset, :drive_service_account_json)

    cond do
      get_field(changeset, :drive_auth_mode) != "service_account" ->
        changeset

      # A key is required when a save sets (or clears) the key in service-account mode, not
      # for every save afterwards: a new app starts in this mode without a key (spec 6.11)
      # and must still be able to save its other settings.
      blank?(json) and Map.has_key?(changeset.changes, :drive_service_account_json) ->
        add_error(
          changeset,
          :drive_service_account_json,
          "A JSON key is required because a service account is selected as the Drive authentication method"
        )

      blank?(json) ->
        changeset

      match?({:error, _}, ServiceAccount.parse(json)) ->
        {:error, reason} = ServiceAccount.parse(json)
        add_error(changeset, :drive_service_account_json, reason)

      true ->
        changeset
    end
  end

  @cloud_providers ~w(gemini vertex anthropic openai)

  # Agent Platform's project ID and location go into its endpoint's host name and path
  defp validate_vertex_endpoint(changeset) do
    changeset
    |> update_change(:vertex_project, &(&1 && String.trim(&1)))
    |> update_change(:vertex_location, &(&1 && &1 |> String.trim() |> String.downcase()))
    |> validate_format(:vertex_project, ~r/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/,
      message: "must be a Google Cloud project ID (e.g. my-project-123)"
    )
    |> validate_format(:vertex_location, ~r/^[a-z]+(-[a-z0-9]+)*$/,
      message: "must be a location such as global, us-central1 or asia-northeast1"
    )
  end

  # Cloud mode needs a cloud provider, its API key and a model name; local mode is validated
  # by the existing llm_provider rules.
  defp validate_batch_llm_mode(changeset) do
    changeset = validate_inclusion(changeset, :batch_llm_mode, ["local", "cloud"])

    if get_field(changeset, :batch_llm_mode) == "cloud" do
      changeset
      |> validate_inclusion(:cloud_llm_provider, @cloud_providers,
        message: "must be a cloud provider"
      )
      |> then(fn cs ->
        if blank?(get_field(cs, :cloud_llm_model)),
          do: add_error(cs, :cloud_llm_model, "Specify a model name to run in the cloud"),
          else: cs
      end)
    else
      changeset
    end
  end

  def cloud_providers, do: @cloud_providers

  # "@Company.com " -> "company.com"
  def normalize_domain(nil), do: nil

  def normalize_domain(domain) when is_binary(domain),
    do: domain |> String.trim() |> String.trim_leading("@") |> String.downcase()

  # The chat summary may run on its own provider; when it does, it needs that provider's key
  # and an explicit model name (the batch model belongs to the other provider).
  defp validate_chat_summary_provider(changeset) do
    provider = get_field(changeset, :chat_summary_provider)

    if blank?(provider) do
      changeset
    else
      changeset
      |> validate_inclusion(:chat_summary_provider, @generation_providers,
        message: "is not a supported provider"
      )
      |> then(fn cs ->
        # the batch's provider in effect: the cloud one in cloud mode (F-821)
        batch_provider =
          if get_field(cs, :batch_llm_mode) == "cloud",
            do: get_field(cs, :cloud_llm_provider),
            else: get_field(cs, :llm_provider)

        if provider != batch_provider and blank?(get_field(cs, :chat_summary_model)) do
          add_error(
            cs,
            :chat_summary_model,
            "Specify a model name when the chat summary uses a different provider from the nightly batch"
          )
        else
          cs
        end
      end)
    end
  end

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false
end
