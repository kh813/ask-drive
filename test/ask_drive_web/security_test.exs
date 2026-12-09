defmodule AskDriveWeb.SecurityTest do
  @moduledoc """
  The security checklist as tests (docs/security-checklist.md). Each `describe` is one item
  of the checklist, by its ID (S-xx); run them all with:

      mix test --only security

  Items checked by tests elsewhere name those files in the checklist. A new input (a form,
  a route, a LiveView event) gets a test here, or a line in the checklist that says where
  it is tested.
  """
  use AskDriveWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  @moduletag :security

  # --- S-01 Security headers ------------------------------------------------

  describe "S-01 security headers" do
    test "every page forbids framing by other sites, sniffing and injected <base>/<object>",
         %{conn: conn} do
      conn = get(conn, ~p"/login")

      assert get_resp_header(conn, "x-frame-options") == ["SAMEORIGIN"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "frame-ancestors 'self'"
      assert csp =~ "object-src 'none'"
      assert csp =~ "base-uri 'self'"
    end
  end

  # --- S-02 Session cookie --------------------------------------------------

  describe "S-02 session cookie" do
    test "is HttpOnly and SameSite=Lax; Secure over HTTPS", %{conn: conn} do
      [cookie] = conn |> get(~p"/login") |> get_resp_header("set-cookie") |> session_cookie()
      assert cookie =~ ~r/HttpOnly/i
      assert cookie =~ ~r/SameSite=Lax/i
      refute cookie =~ ~r/;\s*secure/i

      [cookie] =
        build_conn()
        |> get("https://localhost/login")
        |> get_resp_header("set-cookie")
        |> session_cookie()

      assert cookie =~ ~r/;\s*secure/i
    end

    test "signing in gives a new session id (session fixation, N-611)" do
      # UserAuth.log_in_user renews the session; checked through the plug directly
      user = user_fixture()

      conn =
        build_conn()
        |> Plug.Test.init_test_session(%{"planted" => "by attacker"})
        |> Phoenix.Controller.fetch_flash([])
        |> AskDriveWeb.UserAuth.log_in_user(user)

      assert conn.private[:plug_session_info] == :renew
      assert get_session(conn, "planted") == nil
      assert get_session(conn, :user_id) == user.id
    end

    test "the signing key is never a public one (N-624)" do
      alias AskDrive.SecretKeyBase

      placeholder = "D3faul7S3cr3tK3y8as3ForPr0dBuildOnlyMust0verrideInEnvFile123456789012"
      assert SecretKeyBase.insecure?(placeholder)
      assert SecretKeyBase.insecure?(nil)
      assert SecretKeyBase.insecure?("")
      assert SecretKeyBase.insecure?("short")
      refute SecretKeyBase.insecure?(Base.encode64(:crypto.strong_rand_bytes(64)))

      assert_raise RuntimeError, ~r/SECRET_KEY_BASE/, fn ->
        SecretKeyBase.ensure_safe!(true, placeholder)
      end

      # a build or a migration (not serving) is let through
      assert SecretKeyBase.ensure_safe!(false, placeholder) == :ok
    end

    test "production config derives the key from ASK_DRIVE_ENCRYPTION_KEY when SECRET_KEY_BASE is unset" do
      encryption_key = Base.encode64(:crypto.strong_rand_bytes(32))

      config =
        with_env(
          %{"SECRET_KEY_BASE" => nil, "ASK_DRIVE_ENCRYPTION_KEY" => encryption_key},
          fn -> Config.Reader.read!("config/runtime.exs", env: :prod) end
        )

      key = config[:ask_drive][AskDriveWeb.Endpoint][:secret_key_base]
      refute AskDrive.SecretKeyBase.insecure?(key)

      # stable across restarts (sessions survive), different for another installation
      again =
        with_env(
          %{"SECRET_KEY_BASE" => nil, "ASK_DRIVE_ENCRYPTION_KEY" => encryption_key},
          fn -> Config.Reader.read!("config/runtime.exs", env: :prod) end
        )

      assert again[:ask_drive][AskDriveWeb.Endpoint][:secret_key_base] == key

      other =
        with_env(
          %{
            "SECRET_KEY_BASE" => nil,
            "ASK_DRIVE_ENCRYPTION_KEY" => Base.encode64(:crypto.strong_rand_bytes(32))
          },
          fn -> Config.Reader.read!("config/runtime.exs", env: :prod) end
        )

      refute other[:ask_drive][AskDriveWeb.Endpoint][:secret_key_base] == key
    end
  end

  # --- S-03 CSRF ------------------------------------------------------------

  describe "S-03 CSRF" do
    # Phoenix.ConnTest skips the CSRF check; these requests turn it back on
    defp with_csrf_check(conn), do: put_private(conn, :plug_skip_csrf_protection, false)

    test "every form POST without the page's CSRF token is refused" do
      user = user_fixture(admin_eligible: true)

      for {path, params} <- [
            {"/login/ldap", %{"ldap" => %{"email" => "a@example.com", "password" => "x"}}},
            {"/admin/elevate", %{"admin" => %{"password" => "x"}}},
            {"/it-support/unlock", %{"chat_access" => %{"password" => "x"}}},
            {"/it-support/admin/elevate", %{"admin" => %{"password" => "x"}}}
          ] do
        assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
          build_conn() |> log_in_user(user) |> with_csrf_check() |> post(path, params)
        end
      end
    end

    test "the LiveView socket gets no session without the page's CSRF token" do
      # Phoenix.LiveView.Socket only reads the session when the connect params carry a
      # valid _csrf_token (checked by Phoenix), so check_origin: false (config/runtime.exs,
      # one site reached under many host names) can't be used to drive a signed-in screen
      # from another site. This test pins the option that makes it so.
      assert {:session, _} =
               AskDriveWeb.Endpoint.__sockets__()
               |> Enum.find_value(fn {"/live", _mod, opts} -> opts[:websocket][:connect_info] end)
               |> Enum.find(&match?({:session, _}, &1))
    end
  end

  # --- S-04 Redirects stay on this site --------------------------------------

  describe "S-04 open redirect" do
    test "the sign-in page doesn't remember another site as the place to return to", %{
      conn: conn
    } do
      for evil <- ["//evil.example/", "/\\evil.example", "https://evil.example/", "evil"] do
        conn = get(conn, ~p"/login?#{%{return_to: evil}}")
        assert get_session(conn, :user_return_to) == nil, "kept #{inspect(evil)}"
      end

      conn = get(conn, ~p"/login?#{%{return_to: "/it-support"}}")
      assert get_session(conn, :user_return_to) == "/it-support"
    end

    test "switching the language goes back only to a path on this site", %{conn: conn} do
      for {referer, expected} <- [
            {"http://localhost/it-support?x=1", "/it-support?x=1"},
            {"https://evil.example/phish", "/phish"},
            {"http://localhost//evil.example/", "/"},
            {"http://localhost/\\evil.example", "/"},
            {"javascript:alert(1)", "/"}
          ] do
        conn = conn |> put_req_header("referer", referer) |> get(~p"/locale/en")
        assert redirected_to(conn) == expected, "Referer #{inspect(referer)}"
      end
    end

    test "Google sign-in keeps only a path on this site to return to", %{conn: conn} do
      {:ok, _} =
        AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
          google_client_id: "id.apps.googleusercontent.com",
          google_client_secret: "secret",
          oauth_login_enabled: true
        })

      conn = get(conn, ~p"/auth/google?#{%{return_to: "//evil.example/"}}")

      if get_session(conn, :oauth_state),
        do: assert(get_session(conn, :oauth_return_to) == "/")
    end
  end

  # --- S-05 Authentication and authorization on every route ------------------

  describe "S-05 access control" do
    test "admin pages and downloads need a signed-in, elevated administrator", %{conn: conn} do
      for path <- ["/admin", "/admin/client-certs/anything", "/it-support/admin"] do
        conn = get(conn, path)
        assert redirected_to(conn) =~ "/login", "#{path} let a signed-out visitor in"
      end

      user = user_fixture()
      signed_in = log_in_user(build_conn(), user)

      for path <- ["/admin", "/admin/client-certs/anything", "/it-support/admin"] do
        conn = get(signed_in, path)
        assert conn.status in [302, 403], "#{path} let a non-admin in"
        refute redirected_to(conn) =~ ~r{^/admin$|^/it-support/admin$}
      end
    end

    test "an eligible administrator who is not elevated gets the elevation prompt" do
      admin = user_fixture(admin_eligible: true)
      conn = build_conn() |> log_in_user(admin) |> get(~p"/admin")
      assert redirected_to(conn) =~ "/admin/elevate"
    end

    test "a disabled account's session no longer signs anyone in (F-918)" do
      user = user_fixture()
      conn = log_in_user(build_conn(), user)
      {:ok, _} = user |> Ecto.Changeset.change(status: "disabled") |> AskDrive.Repo.update()

      assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/it-support")
      assert to =~ "/login"
    end

    test "the Drive connection can't be removed with a GET (a link or an <img>)", %{conn: conn} do
      admin = user_fixture(admin_eligible: true)
      conn = conn |> log_in_admin(admin) |> get("/auth/google?app=it-support")
      # GET /auth/google starts a sign-in; it never disconnects
      refute conn.resp_body =~ "連携を解除しました"
    end
  end

  # --- S-06 Brute force -------------------------------------------------------

  describe "S-06 throttling of guesses" do
    test "wrong passphrases lock the user out of that desk after 5 tries (N-619)" do
      setting = AskDrive.Settings.get_setting!()
      hash = AskDrive.Accounts.AdminAccess.hash_password("correct horse battery")

      {:ok, _} =
        setting
        |> Ecto.Changeset.change(access_password_enabled: true, access_password_hash: hash)
        |> AskDrive.Repo.update()

      user = user_fixture()

      for _ <- 1..5 do
        build_conn()
        |> log_in_user(user)
        |> post(~p"/it-support/unlock", %{"chat_access" => %{"password" => "wrong"}})
      end

      # even the right one is refused now, from a fresh browser (no device cookie)
      conn =
        build_conn()
        |> log_in_user(user)
        |> post(~p"/it-support/unlock", %{
          "chat_access" => %{"password" => "correct horse battery"}
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "受け付けません"
      refute get_session(conn, "unlocked_app_it-support")
    end
  end

  # --- S-07 Output escaping (XSS) ---------------------------------------------

  describe "S-07 XSS" do
    test "a question is shown as text, not markup", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())
      {:ok, view, _} = live(conn, ~p"/it-support")

      html =
        view
        |> form("#chat-form", %{"question" => ~s|<img src=x onerror="alert(1)">質問|})
        |> render_submit()

      refute html =~ "<img src=x"
      assert html =~ "&lt;img src=x"
    end

    test "the AI summary's Markdown can't add tags, links or images" do
      html =
        AskDriveWeb.SummaryMarkdown.to_html("""
        # <script>alert(1)</script>
        - [click](javascript:alert(1))
        - ![x](https://evil.example/x.png)
        **<b onmouseover=alert(1)>bold</b>** `<i>code</i>`
        """)

      refute html =~ "<script"
      refute html =~ "<a "
      refute html =~ "<img"
      refute html =~ "<b "
      refute html =~ "<i>"
      assert html =~ "&lt;script&gt;"
    end
  end

  # --- S-08 Input size --------------------------------------------------------

  describe "S-08 input size" do
    test "an over-long question is refused, not sent to the model (F-440)", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())
      {:ok, view, _} = live(conn, ~p"/it-support")
      max = AskDriveWeb.ChatLive.max_question_length()

      assert has_element?(view, ~s(#chat-input[maxlength="#{max}"]))

      long = String.duplicate("あ", max + 1)
      html = view |> form("#chat-form", %{"question" => long}) |> render_submit()

      assert html =~ "#{max}"
      refute has_element?(view, "#answer-loading")
      refute html =~ String.duplicate("あ", 50)

      # the limit itself is still accepted
      ok = String.duplicate("あ", max)
      html = view |> form("#chat-form", %{"question" => ok}) |> render_submit()
      assert html =~ String.duplicate("あ", 50)
    end

    test "uploads in the admin screen have a size limit" do
      source = File.read!("lib/ask_drive_web/live/admin_live.ex")

      for [line] <- Regex.scan(~r/allow_upload\([^\n]+/, source) do
        assert line =~ "max_file_size:", "no max_file_size: #{line}"
      end
    end
  end

  # --- S-09 Injection -----------------------------------------------------------

  describe "S-09 injection" do
    test "FTS5 syntax in a question is searched as text, never an error" do
      for q <- [
            ~s("unbalanced),
            "NEAR(a b",
            "content: x",
            "a OR b AND NOT",
            "* ^ ( )",
            "'; DROP TABLE chunks; --"
          ] do
        assert is_list(AskDrive.Retrieval.keyword_search(q))
      end

      assert AskDrive.Repo.query!("SELECT count(*) FROM chunks").rows
    end

    test "LIKE wildcards in the directory search match only themselves" do
      assert AskDrive.Ldap.Directory.suggest("%") == []
      assert AskDrive.Ldap.Directory.suggest("_") == []
    end

    test "no SQL is built by interpolating a value, outside the reviewed places" do
      # the places that do build SQL text escape what they put in it (quotes doubled,
      # identifiers quoted); a new one needs review and a line here
      reviewed = ["lib/ask_drive/backup.ex", "lib/ask_drive/updates/temp_repo.ex"]

      offenders =
        for path <- Path.wildcard("lib/**/*.ex"),
            path not in reviewed,
            line <- File.stream!(path),
            line =~ ~r/(Repo\.query!?|SQL\.query!?|fragment)\(\s*"[^"]*#\{/,
            do: "#{path}: #{String.trim(line)}"

      assert offenders == []
    end

    test "no shell command is built from a string (System.cmd with argument lists only)" do
      offenders =
        for path <- Path.wildcard("lib/**/*.ex"),
            line <- File.stream!(path),
            line =~ ~r/:os\.cmd|System\.shell/,
            do: "#{path}: #{String.trim(line)}"

      assert offenders == []
    end

    test "user input is never turned into atoms" do
      offenders =
        for path <- Path.wildcard("lib/ask_drive_web/**/*.ex"),
            line <- File.stream!(path),
            line =~ ~r/String\.to_atom\(|binary_to_atom\(/,
            do: "#{path}: #{String.trim(line)}"

      assert offenders == []
    end
  end

  # --- S-10 Secrets ---------------------------------------------------------------

  describe "S-10 secrets" do
    test "secret settings are redacted from inspect (logs and error pages, N-621)" do
      setting = %AskDrive.Settings.Setting{
        google_client_secret: "GOCSPX-supersecret",
        drive_service_account_json: ~s({"private_key": "supersecret"}),
        google_chat_webhook_url: "https://chat.googleapis.com/supersecret"
      }

      refute inspect(setting) =~ "supersecret"
    end

    test "no secret file is in the repository" do
      {files, 0} = System.cmd("git", ["ls-files"])

      leaked =
        files
        |> String.split("\n", trim: true)
        |> Enum.filter(
          &(&1 =~ ~r{(^|/)(\.env\.prod|setup_code|.*\.(pem|key|p12|db))$} and
              not String.starts_with?(&1, "test/fixtures/"))
        )

      assert leaked == []
    end
  end

  # --- helpers --------------------------------------------------------------------

  defp session_cookie(headers),
    do: Enum.filter(headers, &String.starts_with?(&1, "_ask_drive_key="))

  defp with_env(vars, fun) do
    saved = Map.new(vars, fn {k, _} -> {k, System.get_env(k)} end)
    Enum.each(vars, fn {k, v} -> if v, do: System.put_env(k, v), else: System.delete_env(k) end)

    try do
      fun.()
    after
      Enum.each(saved, fn {k, v} -> if v, do: System.put_env(k, v), else: System.delete_env(k) end)
    end
  end
end
