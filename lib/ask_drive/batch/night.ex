defmodule AskDrive.Batch.Night do
  @moduledoc """
  The nightly batch across desks (spec F-355, F-841), in two passes:

    1. **Import** (sync, invalidate, embed: phases 1-3) for every desk, one at a time
       (F-1107: the embedding model is shared), the least imported first (share of its
       documents indexed; a desk with none yet goes first). A document that isn't imported
       can't even be found by search, and importing is the shorter part. Each run is then
       left "waiting".
    2. **Generate** (QA generation, then phases 5-6) for the waiting desks:
       - the desks generating on a **cloud API** all at once, each until the cut-off: their
         rate limits belong to the API key, and the desks using the same key share its
         slots (`AskDrive.LLM.QuotaLimiter`), first come first served;
       - meanwhile the desks generating on the **local LLM** one at a time (one model, one
         generation at a time), the least covered first (share of its chunks that need no
         more generation). The time left until the cut-off is shared between them in
         proportion to the chunks each still has to generate, recomputed as each desk
         finishes, so time one doesn't use goes to the next — no desk can take the whole
         night and leave the others none.

  The cut-off is fixed once, at the start of the night: a desk whose turn comes after it
  generates nothing (it used to compute its own cut-off when it started, and one starting
  after 08:00 got the next morning's).

  While it goes through the desks this process is registered under this module's name, so
  `Scheduler.running_anywhere?/0` holds (no manual run starts in between, and the night
  window doesn't start a second one).
  """
  require Logger
  import Ecto.Query, warn: false

  alias AskDrive.Apps
  alias AskDrive.Batch.{BatchRun, Scheduler}
  alias AskDrive.Documents.{Chunk, Document}
  alias AskDrive.{Repo, Settings}

  @doc "Whether the nightly batch is going through the desks."
  def running?, do: Process.whereis(__MODULE__) != nil

  @doc """
  The night in progress: `%{slugs: desks, cutoff: when generation stops, started_at: ...}`,
  or nil. An update pausing it continues it after the restart from this (F-1503).
  """
  def current, do: if(running?(), do: :persistent_term.get({__MODULE__, :current}, nil))

  defp prune_usage_logs do
    case AskDrive.Metrics.prune_old_logs() do
      0 -> :ok
      n -> Logger.info("Nightly batch: deleted #{n} API usage log(s) older than 90 days")
    end

    # and who asked how much (F-1415), kept as long
    case AskDrive.Usage.prune() do
      0 -> :ok
      n -> Logger.info("Nightly batch: deleted #{n} question usage row(s) older than 90 days")
    end
  rescue
    e -> Logger.warning("Could not prune the API usage logs: #{Exception.message(e)}")
  end

  @doc "Runs the nightly batch for `apps` (in this process, which it registers)."
  def run(apps, opts \\ []) do
    # one night at a time (the clock and a resume after an update could both start one):
    # registered before anything, so a second one stops here without touching the first
    # one's runs
    case register() do
      :ok -> do_run(apps, opts)
      :already_running -> {:error, :already_running}
    end
  end

  defp register do
    Process.register(self(), __MODULE__)
    :ok
  rescue
    ArgumentError -> :already_running
  end

  defp do_run(apps, opts) do
    cutoff =
      Keyword.get_lazy(opts, :cutoff, fn ->
        Scheduler.calculate_deadline(Settings.platform_setting!())
      end)

    Logger.info(
      "Nightly batch: #{length(apps)} desk(s), generation until #{inspect(cutoff)} (F-355)"
    )

    :persistent_term.put({__MODULE__, :current}, %{
      slugs: Enum.map(apps, & &1.slug),
      cutoff: cutoff,
      started_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })

    # the API usage logs and the question usage are kept for 90 days (F-1411, F-1415)
    Apps.each(fn _app -> prune_usage_logs() end)

    # An update about to restart refuses new runs and pauses the waiting ones (F-1503), so
    # both passes then just run out; the night is continued after the restart.
    waiting = import_pass(apps)
    generate_pass(waiting, cutoff)

    # the platform database (users, desks, their administrators, certificates) once a night:
    # each desk's run copies only its own database, and the first desk's (which shares it)
    # may not have run
    backup_platform()
    :ok
  after
    # a desk still waiting here never got its turn (the night crashed): say so, rather than
    # leave it waiting forever. "failed" still counts as the night's run, so a crash that
    # recurs isn't retried every minute.
    Apps.each(fn _app ->
      Repo.update_all(from(b in BatchRun, where: b.status == "waiting"),
        set: [
          status: "failed",
          finished_at: DateTime.utc_now() |> DateTime.truncate(:second),
          error: "夜間バッチが途中で終了したため、想定QAの生成を行いませんでした"
        ]
      )
    end)

    if Process.whereis(__MODULE__) == self() do
      :persistent_term.erase({__MODULE__, :current})
      Process.unregister(__MODULE__)
    end
  end

  defp backup_platform do
    AskDrive.Backup.backup_platform_unless_recent(12 * 3600)
  rescue
    e -> Logger.warning("Nightly batch: platform backup failed: #{Exception.message(e)}")
  end

  # --- Pass 1: import ----------------------------------------------------------------------

  defp import_pass(apps) do
    apps
    |> import_queue()
    |> Enum.flat_map(fn app ->
      Logger.info("Nightly batch: #{app.slug} imports")

      result =
        on_desk(app, nil, fn ->
          Scheduler.run_batch(trigger: "auto", stage: :ingest, night: true)
        end)

      case result do
        {:ok, %BatchRun{status: "waiting", id: id}} -> [{app, id}]
        _ -> []
      end
    end)
  end

  @doc "`apps` in the order they import: the least imported first (ties keep their order)."
  def import_queue(apps) do
    apps
    |> Enum.map(&{&1, on_desk(&1, 2.0, fn -> import_order() end)})
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Where the current app goes in the import pass: lower first. The share of its documents
  imported, or -1 with none yet (a new desk: everything is still to import).
  """
  def import_order do
    total = Repo.aggregate(Document, :count)
    indexed = Repo.aggregate(from(d in Document, where: d.status == "indexed"), :count)
    if total == 0, do: -1.0, else: indexed / total
  end

  # --- Pass 2: generate --------------------------------------------------------------------

  defp generate_pass(waiting, cutoff) do
    {local, cloud} = Enum.split_with(waiting, fn {app, _id} -> on_desk(app, false, &local?/0) end)

    # each cloud desk in its own task, the local ones in turn in another; all until the
    # cut-off. Unlinked: one desk crashing (resume_batch records it) leaves the others going.
    lanes =
      Enum.map(cloud, fn {app, id} -> fn -> generate_cloud(app, id, cutoff) end end) ++
        if(local == [],
          do: [],
          else: [fn -> local |> generate_queue() |> generate_in_turn(cutoff) end]
        )

    AskDrive.TaskSupervisor
    |> Task.Supervisor.async_stream_nolink(lanes, & &1.(),
      max_concurrency: max(length(lanes), 1),
      ordered: false,
      timeout: :infinity
    )
    |> Stream.run()
  end

  # One desk's part of the night. A desk that can't be used any more (its database stopped,
  # or it was deleted during the night) is skipped, and the other desks go on.
  defp on_desk(app, default, fun) do
    if Apps.available?(app) and Apps.get_by_slug(app.slug) do
      Apps.with_app(app, fun)
    else
      default
    end
  rescue
    e ->
      Logger.error("Nightly batch: #{app.slug} failed: #{Exception.message(e)}")
      default
  end

  defp local?, do: AskDrive.LLM.local_generation?(Settings.get_setting!())

  defp generate_cloud(app, id, cutoff) do
    Logger.info(
      "Nightly batch: #{app.slug} generates on a cloud API until #{inspect(cutoff)} (F-841)"
    )

    on_desk(app, nil, fn -> Scheduler.resume_batch(id, deadline: cutoff, night: true) end)
  end

  @doc """
  The waiting `{app, run_id}`s on the local LLM in the order they generate, each with its
  `backlog/0`: the least covered first (ties keep their order).
  """
  def generate_queue(waiting) do
    waiting
    |> Enum.map(fn {app, id} ->
      {app, id, on_desk(app, %{pending: 0, coverage: 2.0}, fn -> backlog() end)}
    end)
    |> Enum.sort_by(fn {_app, _id, backlog} -> backlog.coverage end)
  end

  defp generate_in_turn([], _cutoff), do: :ok

  defp generate_in_turn([{app, id, backlog} | rest], cutoff) do
    deadline = share_deadline(backlog.pending, Enum.map(rest, &elem(&1, 2).pending), cutoff)

    Logger.info(
      "Nightly batch: #{app.slug} generates #{backlog.pending} chunk(s) until #{inspect(deadline)}"
    )

    on_desk(app, nil, fn -> Scheduler.resume_batch(id, deadline: deadline, night: true) end)
    generate_in_turn(rest, cutoff)
  end

  @doc """
  When a desk on the local LLM with `pending` chunks to generate must stop, with `others`
  (the later local desks' pending counts) still to go: its share of the time left until
  `cutoff`, in proportion to its pending chunks; the last desk gets all of it. Never past
  the cut-off.
  """
  def share_deadline(pending, others, cutoff, now \\ DateTime.utc_now()) do
    left = max(DateTime.diff(cutoff, now), 0)
    all = pending + Enum.sum(others)

    share =
      cond do
        others == [] -> left
        all == 0 -> 0
        true -> div(left * pending, all)
      end

    now |> DateTime.add(share) |> DateTime.truncate(:second)
  end

  @doc """
  The current app's generation backlog: chunks still to generate (as the generate phase
  picks them), and the share of all chunks that need none (lower: generated first).
  """
  def backlog do
    pending =
      Repo.one(
        from c in subquery(Scheduler.pending_generation_query() |> select([c], c.id)),
          select: count()
      )

    total = Repo.aggregate(Chunk, :count)
    coverage = if total == 0, do: 1.0, else: 1 - pending / total
    %{pending: pending, total: total, coverage: coverage}
  end
end
