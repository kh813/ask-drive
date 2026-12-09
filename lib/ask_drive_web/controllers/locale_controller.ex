defmodule AskDriveWeb.LocaleController do
  use AskDriveWeb, :controller

  @supported_locales AskDriveWeb.Plugs.SetLocale.supported_locales()

  def set_locale(conn, %{"locale" => locale}) do
    locale =
      if locale in @supported_locales,
        do: locale,
        else: AskDriveWeb.Plugs.SetLocale.default_locale()

    redirect_to =
      case get_req_header(conn, "referer") do
        [referer | _] when is_binary(referer) and referer != "" ->
          # back to the page it came from on this site: only its path, and never one that
          # a browser would read as another host ("//evil.example", "/\\evil.example") (N-625)
          uri = URI.parse(referer)

          case local_path(uri.path) do
            nil -> ~p"/"
            path -> if uri.query, do: "#{path}?#{uri.query}", else: path
          end

        _ ->
          ~p"/"
      end

    conn
    |> put_session("locale", locale)
    |> redirect(to: redirect_to)
  end

  defp local_path("/" <> rest = path) do
    if String.starts_with?(rest, ["/", "\\"]) or String.contains?(path, ["\r", "\n"]),
      do: nil,
      else: path
  end

  defp local_path(_), do: nil
end
