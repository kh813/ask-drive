defmodule AskDriveWeb.SystemNotices do
  @moduledoc """
  Server-wide notices for every LiveView page (mounted in every live_session): when the server
  is about to restart into an update, each open page is told to show "updating" until it can
  reconnect, and then reloads on the new version (spec F-1505; `assets/js/app.js`).
  """
  use Gettext, backend: AskDriveWeb.Gettext

  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(AskDrive.PubSub, "system")
      watch_client_cert(socket)
    end

    {:cont, attach_hook(socket, :system_notices, :handle_info, &handle_info/2)}
  end

  # A page open on a device with an AskDrive certificate (spec 6.14) closes as soon as the
  # certificate is revoked: reloaded, the device then gets the explanation page
  defp watch_client_cert(socket) do
    with %{ssl_cert: der} when is_binary(der) <- get_connect_info(socket, :peer_data),
         serial when is_binary(serial) <- AskDrive.ClientCerts.serial(der) do
      Phoenix.PubSub.subscribe(AskDrive.PubSub, AskDrive.ClientCerts.topic(serial))
    end
  end

  defp handle_info(:client_cert_revoked, socket), do: {:halt, redirect(socket, to: "/")}

  defp handle_info({:system_updating, info}, socket) do
    payload = %{
      title: gettext("Updating AskDrive…"),
      message:
        if(info[:to],
          do:
            gettext(
              "Restarting on version %{version}. This page reconnects by itself in about 30 seconds.",
              version: "v#{info.to}"
            ),
          else:
            gettext(
              "Restarting on the new version. This page reconnects by itself in about 30 seconds."
            )
        )
    }

    {:halt, push_event(socket, "askdrive:updating", payload)}
  end

  defp handle_info(_msg, socket), do: {:cont, socket}
end
