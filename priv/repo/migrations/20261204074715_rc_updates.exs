defmodule AskDrive.Repo.Migrations.RcUpdates do
  use Ecto.Migration

  def change do
    # Test (RC) versions (spec 12.9, F-1509–F-1518), platform row: taking RC versions as
    # candidates, the latest RC the last check found and why it can't be updated to, and the
    # changes to redo after the database went back to the pre-RC copy (F-1518, JSON)
    alter table(:settings) do
      add :update_rc_enabled, :boolean, default: false, null: false
      add :update_rc_version, :string
      add :update_rc_blocked, :text
      add :update_redo, :text
    end

    # The migrations' fingerprints (F-1514): the SHA-256 of each migration file as applied,
    # in every database, to tell a migration only an RC had (or one rewritten since)
    create table(:schema_migration_digests, primary_key: false) do
      add :version, :bigint, primary_key: true
      add :digest, :string, null: false
      add :recorded_at, :utc_datetime, null: false
    end
  end
end
