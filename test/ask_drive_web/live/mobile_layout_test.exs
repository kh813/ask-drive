defmodule AskDriveWeb.MobileLayoutTest do
  @moduledoc """
  The chat on phones and tablets (spec F-439). How it looks on a real device is checked by
  hand; these pin down the pieces the layout relies on.
  """
  use AskDriveWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  describe "chat" do
    setup %{conn: conn} do
      %{conn: log_in_user(conn, user_fixture())}
    end

    test "both key hints are there; CSS shows the one for the device", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      assert has_element?(view, "#chat-keys-hint.sm\\:no-touch\\:block")
      # a phone: on the buttons' line; a tablet: under the box, as on a PC
      assert has_element?(
               view,
               "#chat-form-buttons #chat-touch-hint-inline.max-sm\\:touch\\:block"
             )

      assert has_element?(view, "#chat-touch-hint.sm\\:touch\\:tall\\:block")
    end

    test "on a phone only the header and the question box stay put", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      # the status line, the conversation and the AI note scroll as the page's content
      assert has_element?(view, "#chat-shell.max-sm\\:block")
      assert has_element?(view, "#chat-messages.max-sm\\:overflow-visible")
      assert has_element?(view, "#chat-input-bar.max-sm\\:sticky.max-sm\\:bottom-0")
      # the note: under the conversation on a phone, under the box on a PC
      assert has_element?(view, "#chat-shell > #chat-disclaimer-inline.sm\\:hidden")
      assert has_element?(view, "#chat-input-bar #chat-disclaimer.hidden.sm\\:block")
    end

    test "a phone gets the box at full width with the buttons on the line below", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      assert has_element?(view, "#chat-form.flex-col.sm\\:flex-row")
      assert has_element?(view, "#chat-form #chat-form-buttons #send-btn")
    end

    test "on a phone the chat drops what it can do without, keeping names for readers", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/it-support")
      # the header's link to the chat, on the chat itself
      assert has_element?(view, "#chat-nav-link.hidden.sm\\:inline-block")
      # icon-only buttons on the status line
      assert has_element?(view, "#history-btn[aria-label]")

      view |> form("#chat-form", %{"question" => "VPNの設定方法"}) |> render_submit()
      assert has_element?(view, "#reset-chat-btn[aria-label]")
      assert has_element?(view, "#new-question-hint.hidden.sm\\:tall\\:block")
    end

    test "the chat fills the visible height (dvh) left by the banner and header", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      assert has_element?(view, "#app-shell.h-dvh main.flex-1 #chat-shell.h-full #chat-messages")
      assert has_element?(view, "#app-shell.h-dvh #chat-shell #chat-form")
    end

    test "the send button still sends; Stop keeps a label for screen readers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      view |> form("#chat-form", %{"question" => "VPNの設定方法"}) |> render_submit()
      assert has_element?(view, ~s(#stop-btn[aria-label]))
      assert has_element?(view, ~s([data-role="user"]), "VPNの設定方法")
    end

    test "the history search spans the width on a phone", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")
      view |> element("#history-btn") |> render_click()

      assert has_element?(view, "#history-search-form.w-full")
      assert has_element?(view, "#history-search.w-full")
    end

    test "the theme switch makes room on a phone; no note about PCs on the chat", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support")

      assert has_element?(view, "#theme-toggle-wrap.hidden.sm\\:block")
      refute has_element?(view, "#admin-desktop-note")
    end
  end

  describe "admin screens" do
    setup %{conn: conn} do
      admin = user_fixture(admin_eligible: true)
      %{conn: conn |> log_in_admin(admin) |> log_in_app_admin(admin)}
    end

    test "a phone is let in and told the screens are made for a PC", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/it-support/admin")
      assert has_element?(view, "#admin-desktop-note.sm\\:hidden")
      # the admin screens scroll as a page, as before
      refute has_element?(view, "#app-shell.h-dvh")

      {:ok, view, _html} = live(conn, ~p"/admin")
      assert has_element?(view, "#admin-desktop-note.sm\\:hidden")
    end
  end
end
