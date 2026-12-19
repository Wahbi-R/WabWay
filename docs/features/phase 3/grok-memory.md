# Long-term memory for AI assistants (Grok car connector)

Build 446 · 2026-12-19

Grok, the voice assistant in a Tesla, has no memory between drives. wabway-server's new
`POST /grok/mcp` gives it one, and the same memory is shared with the user's other
assistants through `/mcp`.

## Tables (`055_grok_memory.sql`)

| Table | What |
|---|---|
| `memory_notes` | One durable fact per row: `text`, `tags[]`, `source` (`grok`, `claude`, `manual`). Full-text search on `text` (`text_search` generated column, GIN index). |
| `user_profile` | A short hand-written profile (`profile_md`), edited in the server's `/admin`. |
| `car_turns` | One-sentence summary per car exchange. The server deletes rows over 90 days old. |
| `ai_audit_log` | One row per `/grok/mcp` call (`source = 'grok'`). |

`search_memory_notes(p_user_id, p_query, p_limit)` ranks with `ts_rank` (each word as a
prefix, ORed), falls back to ILIKE on text and tags, and returns the newest notes for an
empty query. Only the service role can run it.

RLS is on. Signed-in users can read (and delete) their own notes, profile and car turns.
All writes go through wabway-server with the service role key, always filtered by user id.

## Server side

See `wabway-server/README.md` → "Grok car connector" and `wabway_memory.py`.
