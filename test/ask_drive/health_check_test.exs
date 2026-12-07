defmodule AskDrive.HealthCheckTest do
  use AskDrive.DataCase, async: false

  test "health check runs and checks sqlite-vec and cli" do
    results = AskDrive.HealthCheck.check()
    assert is_map(results)
    assert Map.has_key?(results, :sqlite_vec)
    assert Map.has_key?(results, :llm_generation)
    assert Map.has_key?(results, :llm_embedding)
    assert Map.has_key?(results, :generation_provider)
    assert Map.has_key?(results, :embedding_provider)
    assert Map.has_key?(results, :pdftotext)
    assert Map.has_key?(results, :pandoc)

    # In our environment, sqlite-vec should be loaded
    assert {:ok, _version} = results.sqlite_vec
  end

  test "an API key not registered yet is reported as a step to do, not an auth failure" do
    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.get_setting!(), %{
        llm_provider: "gemini",
        embed_provider: "gemini",
        gemini_api_key: ""
      })

    results = AskDrive.HealthCheck.check()
    assert results.generation_key_missing and results.embedding_key_missing
    assert {:error, msg} = results.llm_generation
    assert msg =~ "API キーが未設定です"
    refute msg =~ "認証に失敗"
  end

  describe "with the cache on (production)" do
    setup do
      Application.put_env(:ask_drive, :health_check_ttl_ms, 60_000)
      on_exit(fn -> Application.put_env(:ask_drive, :health_check_ttl_ms, 0) end)
    end

    test "a recent result is reused, and saving the settings makes a new one" do
      first = AskDrive.HealthCheck.check()
      assert AskDrive.HealthCheck.check() == first

      # settings saved a second later: another provider, checked at once
      setting = AskDrive.Settings.get_setting!()

      {:ok, _} =
        setting
        |> Ecto.Changeset.change(
          llm_provider: "gemini",
          embed_provider: "gemini",
          gemini_api_key: "",
          updated_at: DateTime.add(setting.updated_at, 1)
        )
        |> AskDrive.Repo.update()

      results = AskDrive.HealthCheck.check()
      assert results.generation_key_missing
      refute first[:generation_key_missing]
    end
  end
end
