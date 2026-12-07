defmodule AskDrive.QA do
  @moduledoc """
  Context for managing generated Q&A pairs, answer caching, and question logs.
  """
  import Ecto.Query, warn: false
  alias AskDrive.Repo
  alias AskDrive.QA.{AnswerCache, QAPair, QuestionLog}
  alias AskDrive.Vector

  @doc """
  Lists QA pairs for a given document.
  """
  def list_qa_pairs_for_document(document_id) do
    Repo.all(
      from q in QAPair,
        where: q.document_id == ^document_id,
        order_by: [desc: q.inserted_at]
    )
  end

  @doc """
  Lists all active QA pairs with document preloaded.
  """
  def list_active_qa_pairs do
    Repo.all(
      from q in QAPair,
        where: q.status == "active",
        preload: [:document, :chunk],
        order_by: [desc: q.hit_count]
    )
  end

  @doc """
  Creates a single QA pair record.
  """
  def create_qa_pair(attrs) do
    %QAPair{}
    |> QAPair.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Saves a QA pair along with its question embedding into both PostgreSQL/SQLite tables
  and the `vec_qa_pairs` virtual table in a single transaction.
  """
  def save_qa_pair_with_embedding(attrs, embedding_floats) when is_list(embedding_floats) do
    blob = Vector.encode(embedding_floats)
    json_vec = Vector.to_json(embedding_floats)

    Repo.transaction(fn ->
      {:ok, qa} =
        %QAPair{}
        |> QAPair.changeset(Map.put(attrs, :question_embedding, blob))
        |> Repo.insert()

      Repo.query!(
        "INSERT INTO vec_qa_pairs(qa_pair_id, question_embedding) VALUES (?, ?)",
        [qa.id, json_vec]
      )

      qa
    end)
  end

  @doc """
  Marks QA pairs of a document as stale when the underlying document content changes.
  """
  def mark_stale_by_document(document_id) do
    query = from q in QAPair, where: q.document_id == ^document_id and q.status == "active"
    Repo.update_all(query, set: [status: "stale"])
  end

  @doc """
  Vector search on `vec_qa_pairs` (Tier 1 search).
  """
  def search_qa_vectors(query_embedding, limit \\ 5, opts \\ []) when is_list(query_embedding) do
    # stale QA only when the desk serves it with a warning (serve_stale_qa, F-504)
    statuses = if opts[:include_stale], do: ["active", "stale"], else: ["active"]

    json_vec = Vector.to_json(query_embedding)

    sql = """
    SELECT qa_pair_id, distance
    FROM vec_qa_pairs
    WHERE question_embedding MATCH ? AND k = ?
    ORDER BY distance ASC
    """

    # stale QA keeps its vector until it is regenerated: ask for more neighbours than
    # needed, so the stale ones don't take the places of the active ones
    case Repo.query(sql, [json_vec, limit * 4]) do
      {:ok, %{rows: rows}} ->
        qa_ids = Enum.map(rows, fn [id, _d] -> id end)
        dist_map = Map.new(rows, fn [id, d] -> {id, d} end)

        qas =
          Repo.all(
            from q in QAPair,
              where: q.id in ^qa_ids and q.status in ^statuses,
              preload: [:document, :chunk]
          )

        Enum.map(qas, fn q ->
          dist = Map.get(dist_map, q.id, 1.0)
          similarity = 1.0 - dist
          {q, similarity}
        end)
        |> Enum.sort_by(fn {_q, sim} -> sim end, :desc)
        |> Enum.take(limit)

      _ ->
        []
    end
  end

  @doc """
  Searches the Tier 0 exact match answer cache.
  """
  def get_cached_answer(normalized_question) do
    case Repo.one(
           from c in AnswerCache,
             where: c.normalized_question == ^normalized_question,
             preload: [qa_pair: [:document]]
         ) do
      nil ->
        nil

      %AnswerCache{} = cache ->
        # counted in the database: two people asking the same question at once both count
        Repo.update_all(from(c in AnswerCache, where: c.id == ^cache.id),
          inc: [hit_count: 1],
          set: [last_hit_at: DateTime.utc_now() |> DateTime.truncate(:second)]
        )

        cache.qa_pair
    end
  end

  @doc """
  Stores or updates a Tier 0 cache entry.
  """
  def put_cached_answer(normalized_question, qa_pair_id) do
    case Repo.get_by(AnswerCache, normalized_question: normalized_question) do
      nil ->
        %AnswerCache{}
        |> AnswerCache.changeset(%{
          normalized_question: normalized_question,
          qa_pair_id: qa_pair_id,
          hit_count: 1,
          last_hit_at: DateTime.utc_now()
        })
        |> Repo.insert()

      existing ->
        existing
        |> AnswerCache.changeset(%{
          qa_pair_id: qa_pair_id,
          last_hit_at: DateTime.utc_now()
        })
        # removed meanwhile by the batch: an error, not a failed answer
        |> Repo.update(stale_error_field: :id)
    end
  end

  @doc """
  Lists unresolved Tier 2 / 3 questions from question_log.
  """
  def list_unresolved_questions do
    Repo.all(
      from q in unresolved_query(),
        where: is_nil(q.user_solved_at),
        order_by: [desc: q.asked_at],
        limit: 50
    )
  end

  @doc """
  Questions still waiting for a QA pair: answered from excerpts or not at all, or answered
  from a QA pair the asker then followed up on — that answer didn't settle it (F-433). One
  the asker marked 「解決した」 stays in for the nightly batch (a QA pair answers it at once
  next time) but leaves the admin's list.
  """
  def unresolved_query do
    from q in QuestionLog,
      where:
        is_nil(q.resolved_at) and
          (q.tier_reached in [2, 3] or not is_nil(q.followed_up_at))
  end

  @doc "The asker pressed 「解決した」 under the answer (`true`), or pressed it again to undo (F-433)."
  def mark_solved(log_id, solved?) when is_integer(log_id) do
    at = if solved?, do: DateTime.utc_now() |> DateTime.truncate(:second)
    Repo.update_all(from(q in QuestionLog, where: q.id == ^log_id), set: [user_solved_at: at])
    :ok
  end

  @doc """
  The asker asked a follow-up to the answer: it didn't settle the question, whatever
  answered it (F-433). A 「解決した」 pressed before is taken back.
  """
  def mark_followed_up(log_id) when is_integer(log_id) do
    Repo.update_all(
      from(q in QuestionLog, where: q.id == ^log_id and is_nil(q.followed_up_at)),
      set: [followed_up_at: DateTime.utc_now() |> DateTime.truncate(:second), user_solved_at: nil]
    )

    :ok
  end

  @doc """
  Lists recently resolved questions from question_log.
  """
  def list_resolved_questions do
    Repo.all(
      from q in QuestionLog,
        where: not is_nil(q.resolved_at),
        preload: [resolved_qa: [:document]],
        order_by: [desc: q.resolved_at],
        limit: 50
    )
  end
end
