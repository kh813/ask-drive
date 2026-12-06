defmodule AskDrive.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use AskDrive.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias AskDrive.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import AskDrive.DataCase
    end
  end

  setup tags do
    AskDrive.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid =
      Ecto.Adapters.SQL.Sandbox.start_owner!(AskDrive.Repo,
        shared: not tags[:async],
        ownership_timeout: :infinity
      )

    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    # The sandbox begins each test's transaction as a plain (deferred) BEGIN: the adapter's
    # `default_transaction_mode` isn't used for it. A deferred transaction that reads first
    # and writes later fails at once with "Database busy" while a parallel test holds the
    # write lock (SQLite can't wait there: the snapshot it read may be stale). Writing first
    # — a write that changes nothing — takes the lock at the start, waiting on busy_timeout.
    # A test that needs no write lock (a WAL checkpoint can't run inside a write) opts out
    # with `@tag sandbox_write_lock: false`.
    unless tags[:sandbox_write_lock] == false,
      do: Ecto.Adapters.SQL.query!(AskDrive.Repo, "DELETE FROM schema_migrations WHERE 0")
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
