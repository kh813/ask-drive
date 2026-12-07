defmodule AskDrive.SettingEndpointKeyTest do
  @moduledoc """
  A stored API key never follows its provider's endpoint to a new address (N-620): whoever
  changes the address enters the key again, and the server's own key (environment) only
  goes to the provider's own endpoint.
  """
  use AskDrive.DataCase, async: false

  alias AskDrive.{LLM, Settings}

  setup do
    {:ok, setting} =
      Settings.update_setting(Settings.get_setting!(), %{gemini_api_key: "stored-key-1234"})

    %{setting: setting}
  end

  test "a new endpoint without the key again isn't saved", %{setting: setting} do
    assert {:error, changeset} =
             Settings.update_setting(setting, %{
               "gemini_base_url" => "https://elsewhere.example",
               "gemini_api_key" => ""
             })

    assert %{gemini_base_url: [_]} = errors_on(changeset)
    assert LLM.api_key("gemini", Settings.get_setting!()) == "stored-key-1234"
  end

  test "with the key entered again it is saved", %{setting: setting} do
    assert {:ok, updated} =
             Settings.update_setting(setting, %{
               "gemini_base_url" => "https://proxy.example",
               "gemini_api_key" => "new-key-5678"
             })

    assert updated.gemini_base_url == "https://proxy.example"
  end

  test "the server's own key doesn't go to an endpoint entered in the settings" do
    System.put_env("GEMINI_API_KEY", "server-key")
    on_exit(fn -> System.delete_env("GEMINI_API_KEY") end)

    own = %AskDrive.Settings.Setting{gemini_api_key: nil, gemini_base_url: nil}
    other = %{own | gemini_base_url: "https://elsewhere.example"}

    assert LLM.api_key("gemini", own) == "server-key"
    assert LLM.api_key("gemini", other) == nil
  end
end
