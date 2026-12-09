defmodule AskDrive.SecretKeyBase do
  @moduledoc """
  Refuses to serve pages with a session signing key that anyone can know (spec N-624).

  The session cookie holds who is signed in and whether they are in an admin screen. It is
  signed with the endpoint's `secret_key_base`, so with a key from the public repository
  anyone could write a cookie that signs them in as any user, administrators included.
  `config/runtime.exs` keeps a placeholder only so a production build without the
  environment can compile; the server must never start with it, nor with a key too short
  to sign with.
  """

  @public_placeholder "D3faul7S3cr3tK3y8as3ForPr0dBuildOnlyMust0verrideInEnvFile123456789012"

  # the keys committed for development and tests: public as well
  @public_keys [
    @public_placeholder,
    "OMUkcEvc2Yu3WKYYRbqv4jJobrQGzvc3NXKg6msgGTH2S3cQ64HMJ66hbM3rDqGT",
    "BGIB6mScskOk3KC+AA5RiKdjhFgpmdkY2vhIVSwvGmnx19lYz2h0SxvxRaWF/lMi"
  ]

  @doc "Whether `key` can't be trusted to sign sessions: missing, too short, or public."
  def insecure?(key) when is_binary(key), do: byte_size(key) < 64 or key in @public_keys
  def insecure?(_), do: true

  @doc """
  At boot: raises when the endpoint is about to serve with an insecure key. A Mix task that
  doesn't serve (a build, a migration) is let through.
  """
  def ensure_safe!(server? \\ server?(), key \\ endpoint_key()) do
    if server? and insecure?(key) do
      raise """
      SECRET_KEY_BASE is not set to a secret value. AskDrive refuses to start, since anyone \
      could forge a sign-in with a public key. Set SECRET_KEY_BASE (mix phx.gen.secret) or \
      ASK_DRIVE_ENCRYPTION_KEY in .env.prod.
      """
    end

    :ok
  end

  defp server?, do: Phoenix.Endpoint.server?(:ask_drive, AskDriveWeb.Endpoint)

  defp endpoint_key,
    do: Application.get_env(:ask_drive, AskDriveWeb.Endpoint, [])[:secret_key_base]
end
