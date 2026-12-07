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
  def setup_sandbox(tags, attempts \\ 5) do
    pid = start_owner(tags, 50)

    # The sandbox begins each test's transaction as a plain (deferred) BEGIN: the adapter's
    # `default_transaction_mode` isn't used for it. A deferred transaction that reads first
    # and writes later fails at once with "Database busy" while a parallel test holds the
    # write lock (SQLite can't wait there: the snapshot it read may be stale). Writing first
    # — a write that changes nothing — takes the lock at the start, waiting on busy_timeout.
    # A test that needs no write lock (a WAL checkpoint can't run inside a write) opts out
    # with `@tag sandbox_write_lock: false`.
    #
    # Waiting there can still fail: the statement reads (a snapshot) before it asks for the
    # lock, and when the test holding the lock commits, that snapshot is out of date —
    # SQLite then answers "Database busy" at once (SQLITE_BUSY_SNAPSHOT). The transaction
    # is started over in that case (setup_sandbox/2).
    case take_write_lock(tags) do
      :ok ->
        on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

      :busy when attempts > 1 ->
        Ecto.Adapters.SQL.Sandbox.stop_owner(pid)
        setup_sandbox(tags, attempts - 1)

      :busy ->
        Ecto.Adapters.SQL.Sandbox.stop_owner(pid)
        raise "the test database stayed busy"
    end
  end

  # After a busy start the previous owner was stopped, but the ownership manager may not have
  # dropped this test's allowance yet ({:already, :allowed}): tried again a moment later.
  defp start_owner(tags, tries) do
    Ecto.Adapters.SQL.Sandbox.start_owner!(AskDrive.Repo,
      shared: not tags[:async],
      ownership_timeout: :infinity
    )
  rescue
    e in MatchError ->
      if tries > 1 and match?({:error, {{:badmatch, {:already, :allowed}}, _}}, e.term) do
        Process.sleep(10)
        start_owner(tags, tries - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp take_write_lock(%{sandbox_write_lock: false}), do: :ok

  defp take_write_lock(_tags) do
    case Ecto.Adapters.SQL.query(AskDrive.Repo, "DELETE FROM schema_migrations WHERE 0") do
      {:ok, _} -> :ok
      {:error, %Exqlite.Error{message: "Database busy" <> _}} -> :busy
      {:error, error} -> raise error
    end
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
