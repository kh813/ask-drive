defmodule AskDrive.LLM.Semaphore do
  @moduledoc """
  Concurrency controller for LLM and Embedding execution.
  Prevents memory exhaustion on RAM-constrained environments by limiting simultaneous requests.
  """
  use GenServer

  def start_link(opts \\ []) do
    max_concurrency = Keyword.get(opts, :max_concurrency, 1)
    GenServer.start_link(__MODULE__, max_concurrency, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  For text generation: in a slot when it runs on this machine (Ollama / LM Studio, whose
  memory and CPU allow one at a time); on a cloud API, where requests mostly wait on the
  network and several can be in flight (F-840), in one of its API key's slots, shared with
  the other desks using the same key (F-841, `AskDrive.LLM.QuotaLimiter`).
  """
  def generation(fun) when is_function(fun, 0) do
    setting = AskDrive.Settings.get_setting()

    if AskDrive.LLM.local_generation?(setting) do
      run(fun)
    else
      AskDrive.LLM.QuotaLimiter.run(
        AskDrive.LLM.quota_key(setting),
        AskDrive.LLM.generation_concurrency(setting),
        fun
      )
    end
  end

  @doc """
  For the batch's embeddings: in a slot when the embedding model runs on this machine,
  waiting as long as it takes (another desk's local generation may hold the slot for
  minutes, and giving up would fail that desk's batch); on a cloud API, at once — it uses
  none of this machine's memory, so it doesn't queue behind local work.
  """
  def embedding(setting, fun) when is_function(fun, 0) do
    if AskDrive.LLM.local_embedding?(setting), do: run(fun, :infinity), else: fun.()
  end

  @doc """
  Runs the given function within a concurrency-controlled slot.

  A holder or a waiter that dies (a stopped batch's task) gives its slot or its place back,
  and so does one that gives up waiting after `timeout`: otherwise a slot would be lost for
  good, and with one slot nothing on this machine could generate or embed again until a
  restart.
  """
  def run(fun, timeout \\ 300_000, server \\ __MODULE__) when is_function(fun, 0) do
    ref = acquire(server, timeout)

    try do
      fun.()
    after
      GenServer.cast(server, {:release, ref})
    end
  end

  defp acquire(server, timeout) do
    GenServer.call(server, {:acquire, self()}, timeout)
  catch
    :exit, {:timeout, _} = reason ->
      # still in the queue (or granted just now): give the place back before failing
      GenServer.cast(server, {:cancel, self()})
      exit(reason)
  end

  @doc "`%{running:, waiting:}`, for tests and the logs."
  def info(server \\ __MODULE__), do: GenServer.call(server, :info)

  @impl true
  def init(max_concurrency) do
    {:ok, %{max: max_concurrency, running: %{}, waiting: :queue.new()}}
  end

  @impl true
  def handle_call({:acquire, pid}, from, state) do
    ref = Process.monitor(pid)
    {:noreply, grant(%{state | waiting: :queue.in({ref, pid, from}, state.waiting)})}
  end

  def handle_call(:info, _from, state),
    do: {:reply, %{running: map_size(state.running), waiting: :queue.len(state.waiting)}, state}

  @impl true
  def handle_cast({:release, ref}, state) do
    Process.demonitor(ref, [:flush])
    {:noreply, drop(state, fn r, _pid -> r == ref end)}
  end

  def handle_cast({:cancel, pid}, state) do
    {:noreply,
     drop(state, fn ref, p ->
       p == pid and Process.demonitor(ref, [:flush])
     end)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, drop(state, fn r, _pid -> r == ref end)}

  defp drop(state, match?) do
    running = Map.reject(state.running, fn {ref, pid} -> match?.(ref, pid) end)
    waiting = :queue.filter(fn {ref, pid, _from} -> not match?.(ref, pid) end, state.waiting)
    grant(%{state | running: running, waiting: waiting})
  end

  # first come, first served, while a slot is free
  defp grant(state) do
    with true <- map_size(state.running) < state.max,
         {{:value, {ref, pid, from}}, waiting} <- :queue.out(state.waiting) do
      GenServer.reply(from, ref)
      grant(%{state | running: Map.put(state.running, ref, pid), waiting: waiting})
    else
      _ -> state
    end
  end
end
