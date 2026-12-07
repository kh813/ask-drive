defmodule AskDriveWeb.ChatLiveTest do
  use AskDriveWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture())}
  end

  test "renders chat page and submits question", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/it-support")
    assert html =~ "AskDrive"
    assert html =~ "chat-form"
    assert has_element?(view, "#chat-disclaimer")

    # Submit question
    html =
      view
      |> form("#chat-form", %{"question" => "社内規定について教えてください"})
      |> render_submit()

    assert html =~ "社内規定について教えてください"
  end

  test "the question box takes several lines (Shift+Enter) and keeps them", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/it-support")
    assert has_element?(view, "textarea#chat-input[phx-hook]")
    assert has_element?(view, "#chat-keys-hint")

    view
    |> form("#chat-form", %{"question" => "VPNに接続できません。\nエラーは 809 です。"})
    |> render_submit()

    assert view
           |> element(~s([data-role="user"] p.whitespace-pre-wrap), "エラーは 809 です。")
           |> render() =~ "VPNに接続できません。\nエラーは 809 です。"
  end

  test "answers asynchronously: question first, then the answer bubble", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "USBメモリの利用ルールは？"})
    |> render_submit()

    html = render_async(view, 20_000)
    assert html =~ "USBメモリの利用ルールは？"
    assert html =~ "Unanswered" or html =~ "未回答"
    refute has_element?(view, "#answer-loading")
  end

  # The answer is held in the (slow) query embedding when the test starts over: stopped
  # while reading the database instead, the killed task would take the test's shared
  # sandbox connection with it (a real pool just reconnects).
  defp hold_answers_in_embedding do
    {server, url} = AskDrive.StubOllama.start!(self())
    on_exit(fn -> Process.exit(server, :normal) end)
    AskDrive.StubOllama.put_embed_delay(10_000)

    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        ollama_host: url,
        embed_provider: "ollama"
      })
  end

  test "starting over while an answer is on its way drops that answer", %{conn: conn} do
    hold_answers_in_embedding()
    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "USBメモリの利用ルールは？"})
    |> render_submit()

    assert_receive {:stub_embed, _}, 5_000

    view |> element("#reset-chat-btn") |> render_click()
    html = render_async(view, 20_000)

    refute html =~ "USBメモリの利用ルールは？"
    refute has_element?(view, "#answer-loading")
    assert :sys.get_state(view.pid).socket.assigns.messages == []
  end

  test "Tier 2 excerpts highlight the question's terms", %{conn: conn} do
    # Summary off: this covers the excerpt-only view
    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        chat_summary_enabled: false
      })

    {:ok, doc} =
      %AskDrive.Documents.Document{}
      |> AskDrive.Documents.Document.changeset(%{
        drive_file_id: "chat_hl_doc",
        name: "sme_guideline.pdf",
        mime_type: "application/pdf",
        status: "indexed",
        web_view_link: "https://drive.google.com/file/d/abc/view?usp=drivesdk"
      })
      |> AskDrive.Repo.insert()

    {:ok, _} =
      %AskDrive.Documents.Chunk{}
      |> AskDrive.Documents.Chunk.changeset(%{
        document_id: doc.id,
        position: 0,
        content_hash: "c",
        content: "[文書: sme_guideline.pdf]\nじ じ\nメールやウェブ閲覧に利用せず、USB メモリ、外付け HDD も接続を禁止する。",
        page: 33
      })
      |> AskDrive.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "USBメモリの利用ルールは？"})
    |> render_submit()

    html = render_async(view, 20_000)
    assert html =~ "Relevant excerpts" or html =~ "関連しそうな箇所"
    assert html =~ ~r{<mark[^>]*>USB メモリ</mark>}
    refute html =~ "じ じ"
    assert html =~ "p.33"
    assert html =~ "https://drive.google.com/file/d/abc/view?usp=drivesdk#page=33"
  end

  test "the conversation follows new messages: each question and answer is marked for the scroll hook",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/it-support")
    assert has_element?(view, "#chat-messages[phx-hook][data-count='0']")

    view |> form("#chat-form", %{"question" => "最初の質問"}) |> render_submit()
    render_async(view, 20_000)
    view |> form("#chat-form", %{"question" => "次の質問"}) |> render_submit()
    render_async(view, 20_000)

    # two questions, two answers: the hook scrolls the latest question to the top
    assert has_element?(view, "#chat-messages[data-count='4']")
    assert has_element?(view, "#chat-messages [data-role='user']", "次の質問")
    assert has_element?(view, "#chat-messages [data-role='assistant']")
  end

  test "resets chat history", %{conn: conn} do
    hold_answers_in_embedding()
    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "質問1"})
    |> render_submit()

    assert_receive {:stub_embed, _}, 5_000

    assert render(view) =~ "質問1"

    view
    |> element("#reset-chat-btn")
    |> render_click()

    refute render(view) =~ "質問1"
  end

  test "with login off (POC), visitors chat without signing in (as the guest)" do
    System.put_env("ASK_DRIVE_DISABLE_AUTH", "true")
    on_exit(fn -> System.delete_env("ASK_DRIVE_DISABLE_AUTH") end)

    {:ok, view, _html} = live(build_conn(), ~p"/it-support")
    assert has_element?(view, "#chat-form")

    view
    |> form("#chat-form", %{"question" => "ゲストの質問"})
    |> render_submit()

    assert render(view) =~ "ゲストの質問"
  end

  test "Tier 2 shows a streamed AI summary whose citations link to the sources", %{conn: conn} do
    {server, url} = AskDrive.StubOllama.start!(self())
    on_exit(fn -> Process.exit(server, :normal) end)
    AskDrive.StubOllama.put_generate_pieces(["外部記憶媒体の接続は", "禁止されています [1]。"])

    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        ollama_host: url,
        llm_provider: "ollama",
        embed_provider: "ollama"
      })

    {:ok, doc} =
      %AskDrive.Documents.Document{}
      |> AskDrive.Documents.Document.changeset(%{
        drive_file_id: "sum_doc",
        name: "guide.pdf",
        mime_type: "application/pdf",
        status: "indexed"
      })
      |> AskDrive.Repo.insert()

    {:ok, _} =
      %AskDrive.Documents.Chunk{}
      |> AskDrive.Documents.Chunk.changeset(%{
        document_id: doc.id,
        position: 0,
        content_hash: "s",
        content: "USB メモリ、外付け HDD も接続を禁止する。",
        page: 5
      })
      |> AskDrive.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "USBメモリの利用ルールは？"})
    |> render_submit()

    render_async(view, 20_000)
    html = render_async(view, 20_000)

    assert html =~ "AI Summary" or html =~ "AI による要約"
    assert html =~ "外部記憶媒体の接続は禁止されています"
    assert html =~ ~r{<a href="#src-\d+-1"[^>]*>\[1\]</a>}
    assert html =~ ~r{id="src-\d+-1"}
  end

  test "停止 stops a long summary (and the search before it)", %{conn: conn} do
    {server, url} = AskDrive.StubOllama.start!(self())
    on_exit(fn -> Process.exit(server, :normal) end)
    AskDrive.StubOllama.put_generate_pieces(["外部記憶媒体の接続は禁止されています [1]。"])
    # a local model that takes a long time
    AskDrive.StubOllama.put_generate_delay(30_000)

    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        ollama_host: url,
        llm_provider: "ollama",
        embed_provider: "ollama"
      })

    {:ok, doc} =
      %AskDrive.Documents.Document{}
      |> AskDrive.Documents.Document.changeset(%{
        drive_file_id: "stop_doc",
        name: "guide.pdf",
        mime_type: "application/pdf",
        status: "indexed"
      })
      |> AskDrive.Repo.insert()

    {:ok, _} =
      %AskDrive.Documents.Chunk{}
      |> AskDrive.Documents.Chunk.changeset(%{
        document_id: doc.id,
        position: 0,
        content_hash: "s",
        content: "USB メモリ、外付け HDD も接続を禁止する。",
        page: 5
      })
      |> AskDrive.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/it-support")
    refute has_element?(view, "#stop-btn")

    # while searching: the query embedding waits on a busy model
    AskDrive.StubOllama.put_embed_delay(5_000)
    view |> form("#chat-form", %{"question" => "USBメモリの規則は？"}) |> render_submit()
    assert_receive {:stub_embed, 1}, 5_000
    assert has_element?(view, "#stop-btn")
    view |> element("#stop-btn") |> render_click()
    refute has_element?(view, "#answer-loading")
    refute has_element?(view, "#stop-btn")
    AskDrive.StubOllama.put_embed_delay(0)

    # while the summary is being written
    view |> form("#chat-form", %{"question" => "USBメモリの利用ルールは？"}) |> render_submit()
    assert_receive {:stub_generate, _}, 20_000
    assert has_element?(view, "#stop-btn")
    view |> element("#stop-btn") |> render_click()

    refute has_element?(view, "#stop-btn")
    assert has_element?(view, "#send-btn:not([disabled])")
    html = render(view)
    assert html =~ "Summary stopped" or html =~ "要約を中止しました"
    refute html =~ "外部記憶媒体の接続は禁止されています"
  end

  test "a reasoning model's thinking is kept but collapsed, not mixed into the summary", %{
    conn: conn
  } do
    {server, url} = AskDrive.StubOllama.start!(self())
    on_exit(fn -> Process.exit(server, :normal) end)

    AskDrive.StubOllama.put_generate_pieces([
      "Okay, let's tackle this query.",
      "</think>",
      "持ち出しは許可制です [1]。"
    ])

    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        ollama_host: url,
        llm_provider: "ollama",
        embed_provider: "ollama",
        batch_model: "qwen3:4b"
      })

    {:ok, doc} =
      %AskDrive.Documents.Document{}
      |> AskDrive.Documents.Document.changeset(%{
        drive_file_id: "think_doc",
        name: "guide.pdf",
        mime_type: "application/pdf",
        status: "indexed"
      })
      |> AskDrive.Repo.insert()

    {:ok, _} =
      %AskDrive.Documents.Chunk{}
      |> AskDrive.Documents.Chunk.changeset(%{
        document_id: doc.id,
        position: 0,
        content_hash: "t",
        content: "PCの持ち出しは事前申請による許可制とする。"
      })
      |> AskDrive.Repo.insert()

    {:ok, view, _html} = live(conn, ~p"/it-support")

    view
    |> form("#chat-form", %{"question" => "PCの持ち出しルールは？"})
    |> render_submit()

    render_async(view, 20_000)
    html = render_async(view, 20_000)

    assert html =~ "持ち出しは許可制です"
    assert html =~ "Show AI thinking process" or html =~ "AI の思考過程を表示"
    # the thinking sits inside a <details> (collapsed), after the answer
    assert html =~
             ~r{<details[^>]*>\s*<summary[^>]*>\s*(Show AI thinking process|AI の思考過程を表示).*Okay, let&#39;s tackle this query\.}s

    thinking_label =
      if html =~ "Show AI thinking process", do: "Show AI thinking process", else: "AI の思考過程を表示"

    [answer_part | _] = String.split(html, thinking_label)
    refute answer_part =~ "Okay, let"
  end

  describe "the app's passphrase (spec F-1112)" do
    alias AskDrive.Accounts.{AdminAccess, LoginThrottle}
    alias AskDrive.Settings

    setup do
      {:ok, setting} = AdminAccess.set_access_password(Settings.get_setting!(), "pass12345")
      {:ok, _} = AdminAccess.enable_access_password(setting)
      :ok
    end

    defp unlock(conn, password),
      do: post(conn, "/it-support/unlock", %{"chat_access" => %{"password" => password}})

    test "an unlock sent while the restriction is off does not hold once it is on", %{conn: conn} do
      {:ok, _} = AdminAccess.disable_access_password(Settings.get_setting!())

      sent = unlock(conn, "anything")
      assert redirected_to(sent) == "/it-support"

      {:ok, _} = AdminAccess.enable_access_password(Settings.get_setting!())
      {:ok, view, _html} = live(recycle(sent), ~p"/it-support")
      assert has_element?(view, "#chat-access-form")
    end

    test "locked until the passphrase is given; the unlock holds across reloads", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/it-support")
      assert html =~ "chat-access-form"
      assert has_element?(view, ~s(#chat-access-form[action="/it-support/unlock"][method="post"]))

      # wrong: back to the app with a message, still locked
      bad = unlock(conn, "wrongpwd")
      assert redirected_to(bad) == "/it-support"
      assert Phoenix.Flash.get(bad.assigns.flash, :error) =~ "正しくありません"
      assert Phoenix.Flash.get(bad.assigns.flash, :error) =~ "あと 4 回"

      # right: remembered in the session, so this and later visits open the chat
      good = unlock(conn, "pass12345")
      assert redirected_to(good) == "/it-support"
      assert Phoenix.Flash.get(good.assigns.flash, :info) =~ "解除しました"

      conn = recycle(good)
      {:ok, view, html} = live(conn, ~p"/it-support")
      assert html =~ "chat-form"
      refute has_element?(view, "#chat-access-form")

      {:ok, _view, html} = live(recycle(conn), ~p"/it-support")
      assert html =~ "chat-form"
    end

    test "while locked, a question sent over the socket by hand isn't answered", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")
      render_hook(view, "send_message", %{"question" => "社外秘の手順を教えて"})
      # (the locked screen shows no conversation: look at what the chat took in)
      assert :sys.get_state(view.pid).socket.assigns.messages == []
      assert has_element?(view, "#chat-access-form")
      refute has_element?(view, "#chat-form")
    end

    test "changing the passphrase invalidates earlier unlocks", %{conn: conn} do
      conn = conn |> unlock("pass12345") |> recycle()
      {:ok, _} = AdminAccess.set_access_password(Settings.get_setting!(), "new-pass-678")

      {:ok, view, html} = live(conn, ~p"/it-support")
      assert has_element?(view, "#chat-access-form")
      assert html =~ "chat-access-form"
    end

    test "5 wrong guesses within 5 minutes lock this browser out of the app, not everyone", %{
      conn: conn
    } do
      attacker =
        conn |> put_req_cookie("_askdrive_device", "x") |> Map.put(:remote_ip, {10, 0, 0, 9})

      for _ <- 1..5, do: unlock(attacker, "guess")

      locked = unlock(attacker, "pass12345")
      assert Phoenix.Flash.get(locked.assigns.flash, :error) =~ "まで受け付けません"
      refute get_session(locked, "unlocked_app_it-support")

      # someone else still gets in
      other =
        build_conn()
        |> log_in_user(user_fixture())
        |> Map.put(:remote_ip, {10, 0, 0, 10})
        |> unlock("pass12345")

      assert get_session(other, "unlocked_app_it-support")

      [lock | _] = LoginThrottle.active_locks()
      assert lock.key =~ "access:it-support|"
    end

    test "a fresh device cookie for every guess doesn't give more guesses (N-619)", %{
      conn: conn
    } do
      for i <- 1..5 do
        conn
        |> put_req_cookie("_askdrive_device", "device-#{i}")
        |> Map.put(:remote_ip, {10, 0, 1, i})
        |> unlock("guess")
      end

      locked =
        conn
        |> put_req_cookie("_askdrive_device", "device-new")
        |> Map.put(:remote_ip, {10, 0, 1, 99})
        |> unlock("pass12345")

      assert Phoenix.Flash.get(locked.assigns.flash, :error) =~ "まで受け付けません"
      refute get_session(locked, "unlocked_app_it-support")
    end

    test "with login required, an anonymous visitor is sent to the login page" do
      conn = unlock(build_conn(), "pass12345")
      assert redirected_to(conn) =~ "/login"
    end
  end
end
