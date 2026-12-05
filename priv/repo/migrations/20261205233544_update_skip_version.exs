defmodule AskDrive.Repo.Migrations.UpdateSkipVersion do
  use Ecto.Migration

  def change do
    # Going back to the version before an update (spec F-1513), platform row: the version gone
    # back from, which the nightly automatic update doesn't take again (a newer one it does)
    alter table(:settings) do
      add :update_skip_version, :string
    end
  end
end
