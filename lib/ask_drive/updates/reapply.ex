defmodule AskDrive.Updates.Reapply do
  @moduledoc """
  After the databases went back to the pre-RC copy (spec F-1518): what changed during the RC
  is gone with it, security changes included — a client certificate revoked during the RC
  would be valid again, a person removed would be let in again.

  The RC's platform database (moved aside by `AskDrive.Updates.DbGuard`) is compared with the
  restored one, and

    * applied again (the safe direction): certificates revoked (or deleted) during the RC are
      revoked; people disabled or deleted are disabled; administrator rights taken away (to
      administer AskDrive, or a desk) are taken away;
    * listed as changes to redo: certificates issued during the RC (unusable now: issue them
      again), desks created during the RC, settings changed and Drive authorized again during
      the RC (in the platform database or a desk's).

  The list is kept in the platform settings (`update_redo`) and shown on the update tab until
  an administrator marks it checked. A failure in one step is listed, never raised.
  """
  require Logger

  alias AskDrive.{Apps, Repo}
  alias AskDrive.Updates.TempRepo

  @by "RC 版の間の変更のかけ直し"

  @doc """
  Compares the RC's databases in `result["quarantine"]` with the restored ones and keeps the
  report: `%{"reapplied" => [...], "redo" => [...], "failed" => [...]}`.
  """
  def run(%{"quarantine" => dir, "taken_at" => taken_at} = result) do
    rc_platform = Path.join(dir, "platform.db")
    since = since(taken_at)

    {reapplied, failed1} =
      if File.exists?(rc_platform),
        do: reapply(read_rc(rc_platform)),
        else: {[], ["RC 版の全体の DB が見つかりません（#{rc_platform}）"]}

    {redo, failed2} = redo(dir, since, result["dropped_apps"] || [])

    report = %{
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "version" => result["version"],
      "taken_at" => taken_at,
      "reapplied" => reapplied,
      "redo" => redo,
      "failed" => failed1 ++ failed2
    }

    Apps.platform(fn ->
      AskDrive.Updates.save_platform(%{update_redo: Jason.encode!(report)})
    end)

    Logger.info("Updates: after going back to the pre-RC copy: #{inspect(report)}")
    report
  end

  # "2026-12-04T07:47:15Z" -> "2026-12-04T07:47:15", as SQLite keeps timestamps (ISO, no zone)
  defp since(taken_at), do: taken_at |> String.slice(0, 19) |> String.replace(" ", "T")

  # --- The RC's platform database ------------------------------------------------------------

  defp read_rc(path) do
    TempRepo.with_repo(
      path,
      fn ->
        %{
          certs: rows("SELECT serial, label, revoked_at FROM client_certs"),
          users: rows("SELECT email, status, admin_eligible FROM users"),
          desk_admins:
            rows("SELECT u.email, a.app_slug FROM app_admins a JOIN users u ON u.id = a.user_id")
        }
      end,
      journal: :wal
    )
  end

  defp rows(sql), do: Repo.query!(sql).rows

  # --- Applied again -------------------------------------------------------------------------

  defp reapply(rc) do
    steps = [
      fn -> revoke_certs(rc.certs) end,
      fn -> disable_users(rc.users) end,
      fn -> drop_desk_admins(rc.desk_admins) end
    ]

    Enum.reduce(steps, {[], []}, fn step, {done, failed} ->
      case attempt(fn -> Apps.platform(step) end) do
        {:ok, lines} -> {done ++ lines, failed}
        {:error, message} -> {done, failed ++ ["かけ直しに失敗しました: #{message}"]}
      end
    end)
  end

  defp attempt(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp revoke_certs(rc_certs) do
    rc = Map.new(rc_certs, fn [serial, label, revoked_at] -> {serial, {label, revoked_at}} end)
    now = now()

    lines =
      for [id, serial, label] <-
            rows("SELECT id, serial, label FROM client_certs WHERE revoked_at IS NULL"),
          revoked_or_gone?(rc[serial]) do
        Repo.query!("UPDATE client_certs SET revoked_at = ?, revoked_by = ? WHERE id = ?", [
          now,
          @by,
          id
        ])

        "証明書「#{label || serial}」を失効させ直しました"
      end

    {:ok, lines}
  end

  defp revoked_or_gone?(nil), do: true
  defp revoked_or_gone?({_label, revoked_at}), do: revoked_at != nil

  defp disable_users(rc_users) do
    rc = Map.new(rc_users, fn [email, status, eligible] -> {email, {status, eligible}} end)

    lines =
      for [id, email, status, eligible] <-
            rows("SELECT id, email, status, admin_eligible FROM users"),
          line <- user_changes(id, email, status, eligible, rc[email]) do
        line
      end

    {:ok, lines}
  end

  defp user_changes(id, email, status, eligible, rc) do
    {rc_status, rc_eligible} = rc || {"disabled", 0}

    disable =
      if status == "active" and rc_status != "active" do
        Repo.query!("UPDATE users SET status = 'disabled' WHERE id = ?", [id])
        ["#{email} を無効にし直しました"]
      else
        []
      end

    drop_admin =
      if truthy?(eligible) and not truthy?(rc_eligible) do
        Repo.query!("UPDATE users SET admin_eligible = 0 WHERE id = ?", [id])
        ["#{email} の管理者の権限を取り消し直しました"]
      else
        []
      end

    disable ++ drop_admin
  end

  defp truthy?(v), do: v in [true, 1]

  defp drop_desk_admins(rc_rows) do
    rc = MapSet.new(rc_rows, fn [email, slug] -> {email, slug} end)

    lines =
      for [id, email, slug] <-
            rows(
              "SELECT a.id, u.email, a.app_slug FROM app_admins a JOIN users u ON u.id = a.user_id"
            ),
          not MapSet.member?(rc, {email, slug}) do
        Repo.query!("DELETE FROM app_admins WHERE id = ?", [id])
        "#{email} の窓口 #{slug} の管理者の権限を取り消し直しました"
      end

    {:ok, lines}
  end

  # --- To redo -------------------------------------------------------------------------------

  defp redo(dir, since, dropped) do
    rc_platform = Path.join(dir, "platform.db")

    {lines, failed} =
      [{"全体", rc_platform} | desk_files(dir)]
      |> Enum.filter(fn {_label, path} -> File.exists?(path) end)
      |> Enum.reduce({[], []}, fn {label, path}, {lines, failed} ->
        case attempt(fn -> {:ok, changes_in(label, path, since, label == "全体")} end) do
          {:ok, found} -> {lines ++ found, failed}
          {:error, message} -> {lines, failed ++ ["#{label}: 比べられませんでした（#{message}）"]}
        end
      end)

    desks =
      for slug <- dropped,
          do: "RC 版の間に作った窓口「#{slug}」は消えました（DB は #{dir} に退避しています）。必要なら作り直してください"

    {desks ++ lines, failed}
  end

  defp desk_files(dir) do
    for path <- Path.wildcard(Path.join(dir, "app_*.db")) do
      {"窓口 " <> (path |> Path.basename(".db") |> String.trim_leading("app_")), path}
    end
  end

  defp changes_in(label, path, since, platform?) do
    TempRepo.with_repo(
      path,
      fn ->
        certs =
          if platform? do
            for [serial, l] <-
                  rows_since(
                    "SELECT serial, label FROM client_certs WHERE replace(substr(inserted_at, 1, 19), ' ', 'T') > ?",
                    since
                  ),
                do: "RC 版の間に発行した証明書「#{l || serial}」は使えなくなりました。再発行してください"
          else
            []
          end

        settings =
          if rows_since(
               "SELECT 1 FROM settings WHERE replace(substr(updated_at, 1, 19), ' ', 'T') > ?",
               since
             ) != [],
             do: ["#{label}の設定の、RC 版の間の変更は元に戻りました。必要ならやり直してください"],
             else: []

        drive =
          if table?("google_accounts") and
               rows_since(
                 "SELECT 1 FROM google_accounts WHERE replace(substr(updated_at, 1, 19), ' ', 'T') > ?",
                 since
               ) != [],
             do: ["#{label}の Drive の認証は RC 版より前に戻りました。同期に失敗する場合は認証し直してください"],
             else: []

        certs ++ settings ++ drive
      end,
      journal: :wal
    )
  end

  defp rows_since(sql, since), do: Repo.query!(sql, [since]).rows

  defp table?(name),
    do:
      Repo.query!("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).rows !=
        []

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
