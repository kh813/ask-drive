defmodule AskDrive.Repo.Migrations.UpdateRoute do
  use Ecto.Migration

  def change do
    # The lowest version a release can be updated from (spec 12.10, F-1520–F-1522): what the
    # last check found to update to now (the latest, or a stepping-stone version on the way to
    # it), the whole route, and why no update can start (platform row)
    alter table(:settings) do
      add :update_next_version, :string
      add :update_route, :string
      add :update_blocked, :text
    end
  end
end
