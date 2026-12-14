import Foundation

/// Database tables, the change log, and undo. Each migration runs once, in order.
public enum Schema {
    /// Tables whose every change is logged and can be undone.
    public static let loggedTables = [
        "people", "accounts", "balances", "holdings", "transactions", "investment_txns", "fixed_deposits",
        "ppf_accounts", "metals", "insurance_policies", "properties", "property_owners", "property_papers",
        "loans", "review_items", "category_rules", "watchlist", "label_rules",
    ]

    public static let migrations: [String] = [migration1, migration2, migration3, migration4, migration5, migration6, migration7]

    /// Bank rows get a note and a label, in one upgrade.
    ///
    /// A note is a short description of a bank row, such as why money went to someone in the family (Harsh, 13 December
    /// 2026: "I also want an option in TSP where I could write a brief or a short description about any money that is
    /// transferred among family members").
    ///
    /// A label is Harsh's own short name for a row, given in Everyone's view, such as "Meera's salary" (Harsh, 14 December
    /// 2026: "when we are viewing them together as a family, um, we should have the option to attach certain labels to
    /// certain recurring money movement or even a one-time movement"). The screen keeps it to 40 letters; the database
    /// refuses a blank one (only spaces, tabs, line breaks or no-break spaces) and keeps a loose upper bound, because it
    /// counts code points and a Hindi word or an emoji uses several for one letter. A label rule makes later rows from the same place, in the same direction, into an account
    /// of the same person, get the same label when a statement is read; the person keeps one person's salary label off
    /// another person's row from the same payer. Every rule names its place, its direction and its person, so no two
    /// rules can fit the same row. Label rules are a logged table, so adding or removing one shows in History and Undo
    /// takes it back. Like every other record of a person, a rule holds that person in place: Undo of adding a person
    /// waits until the person's rules are undone.
    ///
    /// The rows' change-log trigger already covers every column, so changes to a note or a label show in History and Undo
    /// takes them back. Undo compares a row with the change log before it puts anything back, so the rows' changes logged
    /// before this upgrade get both as they were then, empty: otherwise undoing a statement read before the upgrade would be
    /// refused, and a note or label written later on one of its rows would go unnoticed. Running it again changes nothing, as
    /// the restore tests do when they bring an older backup's version number back over a database already upgraded.
    static let migration7 = """
    alter table transactions add column if not exists note text;
    alter table transactions add column if not exists label text;
    alter table transactions drop constraint if exists transactions_label_words;
    alter table transactions add constraint transactions_label_words check (btrim(label, E' \\t\\r\\n' || chr(160)) <> '' and char_length(label) <= 200);
    update change_log set before = before || '{"note": null, "label": null}'::jsonb
      where table_name = 'transactions' and before is not null and not (before ? 'note');
    update change_log set after = after || '{"note": null, "label": null}'::jsonb
      where table_name = 'transactions' and after is not null and not (after ? 'note');
    create table if not exists label_rules (
      id serial primary key,
      pattern text not null,              -- the payer's place Harsh picked, one of Categorizer.labelParts
      direction text not null,            -- in or out
      person_id int not null references people(id) deferrable initially deferred,   -- the account's owner
      label text not null,
      created_at timestamptz not null default now(),
      check (btrim(pattern, E' \\t\\r\\n' || chr(160)) <> ''),
      check (direction in ('in', 'out')),
      check (btrim(label, E' \\t\\r\\n' || chr(160)) <> '' and char_length(label) <= 200),
      constraint label_rules_one_label unique (pattern, direction, person_id)
    );
    """

    /// Changes the assistant may not make on its own, such as a delete, a removal from the watchlist or an undo. Each
    /// waits here until Harsh presses Yes or No on the app's own question in the Ask tab
    /// (Harsh, 2026-11-15: "the app itself asks me, "Do you want to delete this?" and this gives me two options: yes or
    /// no"). Nothing typed releases one. A held change goes with its chat when the chat is deleted.
    static let migration6 = """
    create table held_changes (
      id serial primary key,
      chat_id int references chats(id) on delete cascade,
      message_id bigint references chat_messages(id) on delete set null,
      tool text not null,                 -- the change tool that asked
      input jsonb not null,               -- what it asked for, run as it is when Harsh presses Yes
      ask text not null,                  -- the question the card shows, such as: Delete the fixed deposit "Test Bank"?
      status text not null default 'waiting',
      batch_id bigint references batches(id),
      result text,                        -- what happened, in plain words
      told boolean not null default false,   -- the assistant has been told how it was answered
      created_at timestamptz not null default now(),
      decided_at timestamptz,
      check (status in ('waiting', 'releasing', 'done', 'declined', 'failed'))
    );
    create index held_changes_chat on held_changes(chat_id);
    """

    /// The assistant's tables (the AI agent build plan, step 1). The watchlist is a record like any other: its changes
    /// are logged and can be undone. Chats are not: deleting a chat removes it for good, after one check (Harsh,
    /// 2026-11-15), and their messages are kept exactly as sent and received, never edited, because Anthropic checks
    /// that earlier reasoning comes back unchanged.
    static let migration5 = """
    create table watchlist (
      id serial primary key,
      kind text not null,                 -- share, fund, gold, property_area, other
      name text not null,
      code text,                          -- shares and funds: the code price services use (INFY.NS, an ISIN)
      locality text,                      -- a property area: locality and city only, never a house or plot number
      city text,
      person_id int references people(id) deferrable initially deferred,
      note text,                          -- why it is being watched
      target_price numeric,               -- a price you would like to buy at
      last_price numeric,
      last_price_date date,
      added_on date not null default current_date,
      active boolean not null default true,
      bought_on date,
      created_at timestamptz not null default now(),
      check (kind in ('share', 'fund', 'gold', 'property_area', 'other'))
    );

    create table chats (
      id serial primary key,
      title text,                         -- a few words from the first question
      started_on_page text,               -- the page a chat began on in the Ask tab; null when begun in Your Chats
      person_id int,                      -- whose figures were showing when it began (a note, not a link)
      data_version bigint,                -- the change log's position when last answered, to tell when figures changed
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    );

    create table chat_messages (
      id bigserial primary key,
      chat_id int not null references chats(id) on delete cascade,
      seq int not null,
      role text not null,                 -- user, assistant, system (a short note such as today's date)
      content jsonb not null,             -- the content blocks exactly as sent or received
      model text,
      created_at timestamptz not null default now(),
      unique (chat_id, seq),
      check (role in ('user', 'assistant', 'system'))
    );
    -- A chat only grows: a message is never changed, and goes only when its whole chat is deleted (the cascade runs
    -- after the chat row is gone, so it passes this check).
    create or replace function tsp_messages_only_grow() returns trigger language plpgsql as $$
    begin
      if tg_op = 'DELETE' and not exists (select 1 from chats where id = old.chat_id) then return old; end if;
      raise exception 'Chat messages are never changed';
    end $$;
    create trigger chat_messages_only_grow before update or delete on chat_messages for each row execute function tsp_messages_only_grow();

    create table assistant_changes (
      id serial primary key,
      batch_id bigint not null references batches(id),
      chat_id int references chats(id) on delete set null,
      message_id bigint references chat_messages(id) on delete set null,
      reason text,                        -- why, in the assistant's words, so History can show "because you said ..."
      created_at timestamptz not null default now()
    );

    create table news_items (
      id serial primary key,
      source text not null,               -- bse, nse, sebi, rbi, mint, et, google_news, web
      url text not null unique,
      title text not null,
      published_at timestamptz,
      fetched_at timestamptz not null default now(),
      text text,
      holding_id int,                     -- plain numbers, not links: a deleted holding or item can come back with Undo,
      watchlist_id int,                   -- and its news with it; reading leaves out the ones that are gone
      relevant boolean,
      kind text,
      importance int,                     -- 1 to 10
      plain_line text
    );

    create table daily_briefs (
      id serial primary key,
      day date not null unique,
      text text not null,
      model text,
      created_at timestamptz not null default now(),
      seen_at timestamptz
    );

    create table ai_costs (
      id bigserial primary key,
      at timestamptz not null default now(),
      purpose text not null,              -- question, think_harder, title, news_sort, brief, research
      model text not null,
      input_tokens int not null default 0,
      output_tokens int not null default 0,
      cache_read_tokens int not null default 0,
      cache_write_tokens int not null default 0,
      web_searches int not null default 0,
      dollars numeric not null,
      chat_id int references chats(id) on delete set null
    );
    create index ai_costs_at on ai_costs(at);
    """

    /// The weekly reading (Harsh, 2026-11-13): uploaded files wait ("waiting") and are sent together to Claude's batch
    /// service on Sunday evening at half price ("batched" while out; "reread" while waiting for the stronger model). A run is a batch at Anthropic; round 1 is the first
    /// read, round 2 the stronger model's second read for files whose numbers didn't add up, whose first answer is kept
    /// meanwhile in first_answer (with its cost in read_cost). The setting 'weekly.last_run' is when files were last
    /// sent. A run is recorded ("sending") before it goes, so a crash mid-send can't send the same files twice unseen.
    static let migration4 = """
    create table if not exists reading_runs (
      id serial primary key,
      batch_id text unique,               -- Anthropic's id for the batch, saved as soon as it is made
      round int not null,                 -- 1: first read, 2: second read by the stronger model
      sent_at timestamptz not null default now(),
      ended_at timestamptz,
      deleted_at timestamptz,             -- when the batch and its answers were deleted at Anthropic
      status text not null default 'sending' -- sending, sent, done, gone (Anthropic no longer has it), failed (never made)
    );
    alter table documents add column if not exists weekly_batch_id int references reading_runs(id) on delete set null;
    alter table documents add column if not exists first_answer jsonb;
    alter table documents add column if not exists weekly_errors int not null default 0;
    """

    /// Which Claude model read each file (and checked it again, if it did), and what that read cost.
    static let migration3 = """
    alter table documents add column if not exists read_by text;
    alter table documents add column if not exists read_cost numeric;
    """

    /// Safer undo: only the columns a change touched are put back, and only if nothing changed them since.
    /// Price refreshes are ignored. A later change in the way stops the undo and is named.
    /// Also lets a newly ticked mail sender have its earlier mail read.
    static let migration2 = """
    alter table mail_senders add column if not exists backfill_pending boolean not null default false;

    create or replace function tsp_undo_batch(target bigint) returns int language plpgsql as $$
    declare
      r record; cur jsonb; k text; n int := 0; blocker text; setlist text; changed text[];
      -- Market prices and "which file it came from" pointers don't count as someone's change.
      ignored text[] := array['last_price', 'last_price_date', 'price_source', 'updated_at', 'symbol', 'source_doc_id'];
    begin
      if exists (select 1 from batches where id = target and undone_at is not null) then
        raise exception 'TSP_ALREADY_UNDONE';
      end if;
      for r in select * from change_log where batch_id = target order by id desc loop
        execute format('select to_jsonb(t) from %I t where id = $1', r.table_name) into cur using r.row_id;
        select coalesce(b.label, 'an automatic change') into blocker
          from change_log c left join batches b on b.id = c.batch_id
          where c.table_name = r.table_name and c.row_id = r.row_id and c.id > r.id and c.batch_id is distinct from target
            and (b.id is null or b.undone_at is null)
          order by c.id desc limit 1;
        if r.action = 'insert' then
          if cur is null then
            n := n + 1;
            continue;
          end if;
          if (cur - ignored) <> (r.after - ignored) then
            raise exception 'TSP_BLOCKED:%', coalesce(blocker, 'a later change');
          end if;
          execute format('delete from %I where id = $1', r.table_name) using r.row_id;
        elsif r.action = 'delete' then
          if cur is not null then
            raise exception 'TSP_BLOCKED:%', coalesce(blocker, 'a later change');
          end if;
          execute format('insert into %I select * from jsonb_populate_record(null::%I, $1)', r.table_name, r.table_name) using r.before;
        else
          if cur is null then
            raise exception 'TSP_BLOCKED:%', coalesce(blocker, 'a later change');
          end if;
          changed := array(select e.key from jsonb_each(r.after) e
                           where not (e.key = any(ignored)) and (r.before -> e.key) is distinct from e.value);
          foreach k in array changed loop
            if (cur -> k) is distinct from (r.after -> k) then
              raise exception 'TSP_BLOCKED:%', coalesce(blocker, 'a later change');
            end if;
          end loop;
          if coalesce(array_length(changed, 1), 0) > 0 then
            select string_agg(format('%I = x.%I', c, c), ', ') into setlist from unnest(changed) c;
            execute format('update %I t set %s from jsonb_populate_record(null::%I, $1) x where t.id = $2',
                           r.table_name, setlist, r.table_name) using r.before, r.row_id;
          end if;
        end if;
        n := n + 1;
      end loop;
      update batches set undone_at = now() where id = target;
      update batches set undo_of = target where id = nullif(current_setting('tsp.batch', true), '')::bigint;
      return n;
    end $$;
    """

    static let migration1 = """
    create table if not exists meta (key text primary key, value text not null);

    create table batches (
      id bigserial primary key,
      at timestamptz not null default now(),
      label text not null,
      source text not null,           -- upload, email, manual, prices, undo, setup
      undone_at timestamptz,
      undo_of bigint
    );

    create table change_log (
      id bigserial primary key,
      at timestamptz not null default now(),
      batch_id bigint references batches(id),
      table_name text not null,
      row_id bigint not null,
      action text not null,           -- insert, update, delete
      before jsonb,
      after jsonb
    );
    create index change_log_batch on change_log(batch_id);

    create table people (
      id serial primary key,
      name text not null,
      label text not null,            -- Me, Mother, Sister
      sort int not null default 0
    );

    create table mailboxes (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      provider text not null,         -- gmail, yahoo
      address text not null,
      secret_account text not null,   -- keychain account name; the secret itself lives only in the keychain
      status text not null default 'new', -- new, scanning, choose, active, reconnect, error
      status_note text,
      scan_done int not null default 0,
      scan_total int not null default 0,
      scanned_at timestamptz,
      last_sync_at timestamptz,
      last_new_sender_check timestamptz,
      created_at timestamptz not null default now()
    );

    create table mail_senders (
      id serial primary key,
      mailbox_id int not null references mailboxes(id) on delete cascade,
      address text not null,
      display_name text,
      mail_count int not null default 0,
      samples jsonb not null default '[]',
      looks_money boolean not null default false,
      decision text not null default 'undecided', -- keep, skip, undecided, ask
      first_seen date,
      last_seen date,
      unique (mailbox_id, address)
    );

    create table mail_messages (
      id serial primary key,
      mailbox_id int not null references mailboxes(id) on delete cascade,
      provider_id text not null,
      sender text,
      subject text,
      sent_at timestamptz,
      processed_at timestamptz,
      result text,
      unique (mailbox_id, provider_id)
    );

    create table documents (
      id serial primary key,
      sha256 text not null unique,
      file_name text not null,
      stored_name text not null,
      kind text not null,             -- pdf, csv, xlsx, text, image, email
      size_bytes bigint not null default 0,
      source text not null,           -- upload, email
      mailbox_id int references mailboxes(id) on delete set null,
      mail_message_id int references mail_messages(id) on delete set null,
      person_id int references people(id) deferrable initially deferred,
      status text not null default 'new', -- new, locked, reading, done, not_sure, failed, duplicate, undone, stored, waiting, batched, reread
      status_note text,
      doc_type text,                  -- cas, bank_statement, broker_holdings, contract_note, fund_confirmation, us_stocks, insurance, fd, loan, ppf, paper, other
      institution text,
      period_start date,
      period_end date,
      pages int,
      password_label text,            -- which keychain entry opened it (a name only, never the password)
      batch_id bigint references batches(id),
      added_at timestamptz not null default now(),
      read_at timestamptz
    );

    create table accounts (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      kind text not null,             -- bank, cash, demat, folio, broker_us, wallet, card
      institution text not null,
      name text,
      number text,
      currency text not null default 'INR',
      closed boolean not null default false,
      note text,
      created_at timestamptz not null default now()
    );

    create table balances (
      id serial primary key,
      account_id int not null references accounts(id) deferrable initially deferred,
      as_of date not null,
      amount numeric not null,
      source_doc_id int references documents(id) on delete set null,
      unique (account_id, as_of)
    );

    create table holdings (
      id serial primary key,
      account_id int references accounts(id) deferrable initially deferred,
      person_id int references people(id) deferrable initially deferred,
      kind text not null,             -- stock_in, stock_us, mutual_fund, etf, bond, gold_bond, other
      name text not null,
      isin text,
      symbol text,
      plan text,                      -- direct, regular
      metal text,                     -- gold, silver (for funds, ETFs and gold bonds)
      units numeric not null default 0,
      avg_cost numeric,
      invested numeric,
      currency text not null default 'INR',
      last_price numeric,
      last_price_date date,
      price_source text,
      statement_value numeric,
      statement_date date,
      as_of date,
      source_doc_id int references documents(id) on delete set null,
      not_sure boolean not null default false,
      note text,
      updated_at timestamptz not null default now()
    );
    create index holdings_isin on holdings(isin);

    create table transactions (
      id serial primary key,
      account_id int not null references accounts(id) deferrable initially deferred,
      date date not null,
      description text not null,
      amount numeric not null,        -- always positive
      direction text not null,        -- in, out
      balance_after numeric,
      ref text,
      category text,
      category_by text,               -- rule, you, guess
      is_transfer boolean not null default false,
      dedup_key text not null,
      source_doc_id int references documents(id) on delete set null,
      not_sure boolean not null default false,
      created_at timestamptz not null default now()
    );
    create unique index transactions_dedup on transactions(dedup_key);
    create index transactions_date on transactions(date);

    create table investment_txns (
      id serial primary key,
      holding_id int references holdings(id) deferrable initially deferred,
      date date not null,
      type text not null,             -- buy, sell, sip, redeem, switch_in, switch_out, dividend, bonus, split, other
      units numeric,
      price numeric,
      amount numeric,
      ref text,
      dedup_key text not null,
      source_doc_id int references documents(id) on delete set null,
      created_at timestamptz not null default now()
    );
    create unique index investment_txns_dedup on investment_txns(dedup_key);

    create table fixed_deposits (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      bank text not null,
      number text,
      principal numeric not null,
      rate numeric,
      start_date date,
      maturity_date date,
      maturity_amount numeric,
      payout text,                    -- cumulative, monthly, quarterly
      closed boolean not null default false,
      source_doc_id int references documents(id) on delete set null,
      note text
    );

    create table ppf_accounts (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      institution text not null,
      number text,
      balance numeric not null default 0,
      as_of date,
      opened_on date,
      maturity_date date,
      deposited_this_year numeric,
      source_doc_id int references documents(id) on delete set null,
      note text
    );

    create table metals (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      metal text not null,            -- gold, silver
      form text not null,             -- jewellery, coin, bar, digital, other
      description text,
      grams numeric,
      purity text,
      bought_on date,
      cost numeric,
      value numeric,
      value_date date,
      note text
    );

    create table insurance_policies (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      insurer text not null,
      kind text not null,             -- life, term, health, vehicle, home, other
      name text,
      number text,
      sum_assured numeric,
      premium numeric,
      frequency text,                 -- yearly, half_yearly, quarterly, monthly, single
      next_due date,
      start_date date,
      end_date date,
      fund_value numeric,             -- for plans with a cash value
      source_doc_id int references documents(id) on delete set null,
      note text
    );

    create table loans (
      id serial primary key,
      person_id int references people(id) deferrable initially deferred,
      lender text not null,
      kind text not null,             -- home, car, personal, education, gold, card, other
      number text,
      principal numeric,
      outstanding numeric not null default 0,
      as_of date,
      rate numeric,
      emi numeric,
      emi_day int,
      start_date date,
      end_date date,
      property_id int,
      source_doc_id int references documents(id) on delete set null,
      note text
    );

    create table properties (
      id serial primary key,
      name text not null,
      kind text not null,             -- house, flat, land, plot, shop, other
      city text,
      address text,
      area numeric,
      area_unit text,
      bought_on date,
      cost numeric,
      value numeric,
      value_date date,
      rent_monthly numeric,
      tenant text,
      property_tax_yearly numeric,
      tax_due date,
      note text
    );

    create table property_owners (
      id serial primary key,
      property_id int not null references properties(id) deferrable initially deferred,
      person_id int not null references people(id) deferrable initially deferred,
      share numeric not null default 100
    );

    create table property_papers (
      id serial primary key,
      property_id int not null references properties(id) deferrable initially deferred,
      document_id int references documents(id) on delete set null,
      title text not null
    );

    create table review_items (
      id serial primary key,
      created_at timestamptz not null default now(),
      document_id int references documents(id) on delete set null,
      entity_table text,
      entity_id int,
      message text not null,
      status text not null default 'open' -- open, ok, fixed, dismissed
    );

    create table category_rules (
      id serial primary key,
      pattern text not null unique,
      category text not null,
      direction text,                 -- in, out, or null for both
      from_you boolean not null default true,
      created_at timestamptz not null default now()
    );

    create table prices (
      key text not null,              -- ISIN, or SYMBOL for US stocks
      date date not null,
      price numeric not null,
      currency text not null,
      source text not null,
      primary key (key, date)
    );

    create table fx_rates (
      pair text not null,             -- USDINR
      date date not null,
      rate numeric not null,
      source text not null,
      primary key (pair, date)
    );

    create table networth_daily (
      date date not null,
      person_id int not null default 0, -- 0 = everyone
      assets numeric not null,
      liabilities numeric not null,
      primary key (date, person_id)
    );

    -- Change log: every insert, update and delete on a logged table, tagged with its batch.
    create or replace function tsp_log_change() returns trigger language plpgsql as $$
    declare b bigint;
    begin
      -- Daily price refreshes are market data, not changes to the family's records.
      if current_setting('tsp.skip_log', true) = 'on' then
        if tg_op = 'DELETE' then return old; end if;
        return new;
      end if;
      b := nullif(current_setting('tsp.batch', true), '')::bigint;
      if tg_op = 'DELETE' then
        insert into change_log(batch_id, table_name, row_id, action, before, after)
          values (b, tg_table_name, old.id, 'delete', to_jsonb(old), null);
        return old;
      elsif tg_op = 'UPDATE' then
        if to_jsonb(old) = to_jsonb(new) then return new; end if;
        insert into change_log(batch_id, table_name, row_id, action, before, after)
          values (b, tg_table_name, new.id, 'update', to_jsonb(old), to_jsonb(new));
        return new;
      else
        insert into change_log(batch_id, table_name, row_id, action, before, after)
          values (b, tg_table_name, new.id, 'insert', null, to_jsonb(new));
        return new;
      end if;
    end $$;

    -- Undo: reverse a batch's changes, newest first, inside the caller's (new) batch.
    create or replace function tsp_undo_batch(target bigint) returns int language plpgsql as $$
    declare r record; setlist text; n int := 0;
    begin
      if exists (select 1 from batches where id = target and undone_at is not null) then
        raise exception 'This change was already undone';
      end if;
      for r in select * from change_log where batch_id = target order by id desc loop
        if r.action = 'insert' then
          execute format('delete from %I where id = $1', r.table_name) using r.row_id;
        elsif r.action = 'delete' then
          execute format('insert into %I select * from jsonb_populate_record(null::%I, $1)', r.table_name, r.table_name) using r.before;
        else
          select string_agg(format('%I = x.%I', k, k), ', ') into setlist from jsonb_object_keys(r.before) k;
          execute format('update %I t set %s from jsonb_populate_record(null::%I, $1) x where t.id = $2',
                         r.table_name, setlist, r.table_name) using r.before, r.row_id;
        end if;
        n := n + 1;
      end loop;
      update batches set undone_at = now() where id = target;
      update batches set undo_of = target where id = nullif(current_setting('tsp.batch', true), '')::bigint;
      return n;
    end $$;
    """

    static func triggerSQL(for table: String) -> String {
        "create trigger \(table)_log after insert or update or delete on \(table) for each row execute function tsp_log_change();"
    }

    /// Gives every logged table that exists its change-log trigger, if it doesn't have one yet: the first migration's
    /// tables, and any logged table a later migration adds (such as the watchlist).
    static func addMissingTriggers(_ tx: Tx) async throws {
        for t in loggedTables {
            let exists = try await tx.scalarInt("select count(*)::int from pg_class where relname = $1 and relkind = 'r'", [.text(t)]) ?? 0
            let has = try await tx.scalarInt("select count(*)::int from pg_trigger where tgname = $1", [.text("\(t)_log")]) ?? 0
            if exists > 0 && has == 0 { try await tx.execute(triggerSQL(for: t)) }
        }
    }

    /// Applies any migrations not yet run.
    public static func migrate(_ db: DB) async throws {
        try await db.execute("create table if not exists meta (key text primary key, value text not null)")
        let current = Int(try await db.scalarText("select value from meta where key = 'schema_version'") ?? "0") ?? 0
        for (index, sql) in migrations.enumerated() where index + 1 > current {
            try await db.transaction { tx in
                for statement in splitStatements(sql) { try await tx.execute(statement) }
                try await addMissingTriggers(tx)
                try await tx.execute("insert into meta(key, value) values ('schema_version', $1) on conflict (key) do update set value = excluded.value",
                                     [.text(String(index + 1))])
            }
        }
    }

    /// Splits a script on semicolons that end a statement, keeping $$ function bodies whole.
    static func splitStatements(_ sql: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inDollar = false
        var lines = sql.components(separatedBy: "\n")
        lines = lines.map { line in
            if let r = line.range(of: "--"), !line[..<r.lowerBound].contains("'") { return String(line[..<r.lowerBound]) }
            return line
        }
        let text = lines.joined(separator: "\n")
        var i = text.startIndex
        while i < text.endIndex {
            if text[i...].hasPrefix("$$") {
                inDollar.toggle()
                current += "$$"
                i = text.index(i, offsetBy: 2)
                continue
            }
            let ch = text[i]
            if ch == ";" && !inDollar {
                let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { out.append(s) }
                current = ""
            } else {
                current.append(ch)
            }
            i = text.index(after: i)
        }
        let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { out.append(s) }
        return out
    }
}
