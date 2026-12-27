-- Focus history shared by every device, plus the settings they need to agree on.
--
-- Time on the timer is stored as spans. Several devices may report the same stretch, so
-- overlapping spans are merged and nothing counts twice. Time added or removed by hand is
-- stored as entries. A day's total is its spans plus its entries.

alter table public.timers
  add column streak_minutes int not null default 25 check (streak_minutes between 1 and 120),
  -- When the running focus session last started or resumed. Null otherwise.
  add column focus_started_at timestamptz,
  -- Goes up whenever the history changes, so devices know to fetch it again.
  add column focus_revision bigint not null default 0;

-- A focus session already running when this is applied counts from now.
update public.timers set focus_started_at = now() where status = 'running' and phase = 'focus';

-- Tells a device whether this is the history it last synced with.
alter table pomodoro.access add column history_id uuid not null default gen_random_uuid();

create table pomodoro.focus_spans (
  id bigint generated always as identity primary key,
  started_at timestamptz not null,
  ended_at timestamptz not null,
  check (ended_at > started_at)
);
create index on pomodoro.focus_spans (ended_at);

create table pomodoro.focus_entries (
  -- Made by the device, so sending an entry again does nothing.
  id uuid primary key,
  day date not null,
  seconds int not null check (seconds between -86400 and 86400),
  sessions int not null default 0 check (sessions between 0 and 200)
);

-- Focus sessions that ran to the end.
create table pomodoro.focus_completed (
  ended_at timestamptz primary key
);

create function pomodoro.add_span(s timestamptz, e timestamptz) returns void
language plpgsql set search_path = ''
as $$
declare
  first timestamptz := s;
  last timestamptz := e;
  gone record;
begin
  if s is null or e <= s then return; end if;
  for gone in
    delete from pomodoro.focus_spans where started_at <= e and ended_at >= s
    returning started_at, ended_at
  loop
    first := least(first, gone.started_at);
    last := greatest(last, gone.ended_at);
  end loop;
  insert into pomodoro.focus_spans (started_at, ended_at) values (first, last);
end
$$;

-- Two devices can report the same finish a moment apart.
create function pomodoro.add_completed(p_ended timestamptz) returns void
language sql set search_path = ''
as $$
  insert into pomodoro.focus_completed (ended_at)
  select p_ended where not exists (
    select 1 from pomodoro.focus_completed
    where ended_at between p_ended - interval '30 seconds' and p_ended + interval '30 seconds'
  )
$$;

-- Records the focus time so far, if a focus session is running.
create function pomodoro.close_focus(t public.timers, until timestamptz) returns public.timers
language plpgsql set search_path = ''
as $$
begin
  if t.focus_started_at is not null then
    perform pomodoro.add_span(t.focus_started_at, until);
    t.focus_started_at := null;
    t.focus_revision := t.focus_revision + 1;
  end if;
  return t;
end
$$;

create or replace function pomodoro.settle(t public.timers) returns public.timers
language plpgsql set search_path = ''
as $$
declare
  ended timestamptz;
begin
  while t.status = 'running' and t.ends_at <= clock_timestamp() loop
    ended := t.ends_at;
    if t.phase = 'focus' then
      t := pomodoro.close_focus(t, ended);
      perform pomodoro.add_completed(ended);
    end if;
    t := pomodoro.auto_start(pomodoro.next_phase(t), ended);
    t.revision := t.revision + 1;
  end loop;
  return t;
end
$$;

create or replace function pomodoro.save(t public.timers) returns public.timers
language plpgsql set search_path = ''
as $$
begin
  t.updated_at := clock_timestamp();
  update public.timers set
    status = t.status,
    phase = t.phase,
    session_count = t.session_count,
    remaining_seconds = t.remaining_seconds,
    ends_at = t.ends_at,
    focus_minutes = t.focus_minutes,
    short_break_minutes = t.short_break_minutes,
    long_break_minutes = t.long_break_minutes,
    auto_start_breaks = t.auto_start_breaks,
    streak_minutes = t.streak_minutes,
    focus_started_at = t.focus_started_at,
    focus_revision = t.focus_revision,
    revision = t.revision,
    updated_at = t.updated_at
  where id;
  -- Tell open pages to look again. The message carries no data.
  perform realtime.send(
    '{}'::jsonb, 'changed', (select channel from pomodoro.access), false
  );
  return t;
end
$$;

create or replace function pomodoro.reply(t public.timers, accepted boolean) returns jsonb
language sql set search_path = ''
as $$
  select to_jsonb(t) - 'id' - 'focus_started_at'
    || jsonb_build_object(
      'accepted', accepted,
      'seconds_left', extract(epoch from t.ends_at - clock_timestamp()),
      'focus_elapsed', extract(epoch from clock_timestamp() - t.focus_started_at),
      'channel', (select channel from pomodoro.access)
    )
$$;

-- A button press: start, pause, stop or skip. Pass the revision the device was showing: if
-- the timer has moved on since, nothing changes and the reply has accepted = false.
drop function public.timer_command(text, text, bigint, int);
create function public.timer_command(p_token text, p_action text, p_revision bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
  moment timestamptz;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
  moment := clock_timestamp();
  if p_revision is distinct from t.revision then
    return pomodoro.reply(t, false);
  end if;

  case p_action
    when 'start' then
      if t.status = 'running' then return pomodoro.reply(t, true); end if;
      if t.status = 'stopped' then t.remaining_seconds := pomodoro.phase_seconds(t); end if;
      t.status := 'running';
      t.ends_at := moment + make_interval(secs => t.remaining_seconds);
      if t.phase = 'focus' then t.focus_started_at := moment; end if;
    when 'pause' then
      if t.status <> 'running' then return pomodoro.reply(t, true); end if;
      t := pomodoro.close_focus(t, moment);
      t.remaining_seconds := greatest(0, ceil(extract(epoch from t.ends_at - moment)));
      t.status := 'paused';
      t.ends_at := null;
    when 'stop' then
      t := pomodoro.close_focus(t, moment);
      t.status := 'stopped';
      t.ends_at := null;
      t.remaining_seconds := pomodoro.phase_seconds(t);
    when 'skip' then
      t := pomodoro.auto_start(pomodoro.next_phase(pomodoro.close_focus(t, moment)), moment);
    else
      raise exception 'Unknown action: %', p_action using errcode = '22023';
  end case;

  t.revision := t.revision + 1;
  return pomodoro.reply(pomodoro.save(t), true);
end
$$;

-- Changes the shared settings named in p_options and leaves the rest.
create function public.timer_options(p_token text, p_options jsonb) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
  t.focus_minutes := coalesce((p_options ->> 'focus_minutes')::int, t.focus_minutes);
  t.short_break_minutes := coalesce((p_options ->> 'short_break_minutes')::int, t.short_break_minutes);
  t.long_break_minutes := coalesce((p_options ->> 'long_break_minutes')::int, t.long_break_minutes);
  t.auto_start_breaks := coalesce((p_options ->> 'auto_start_breaks')::boolean, t.auto_start_breaks);
  t.streak_minutes := coalesce((p_options ->> 'streak_minutes')::int, t.streak_minutes);
  if t.status = 'stopped' then t.remaining_seconds := pomodoro.phase_seconds(t); end if;
  t.revision := t.revision + 1;
  return pomodoro.reply(pomodoro.save(t), true);
end
$$;

-- Replaces the whole timer. The Mac app keeps working offline, then sends its state here.
-- It reports its own focus spans through focus_log, so none is recorded here: only the Mac
-- knows when the session really stopped.
create or replace function public.timer_put(p_token text, p_state jsonb, p_revision bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
  moment timestamptz;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
  moment := clock_timestamp();
  if p_revision is distinct from t.revision then
    return pomodoro.reply(t, false);
  end if;
  if (p_state ->> 'seconds_left')::float8 > 7200 or (p_state ->> 'focus_elapsed')::float8 not between 0 and 86400 then
    raise exception 'Time out of range' using errcode = '22023';
  end if;

  t.status := p_state ->> 'status';
  t.phase := p_state ->> 'phase';
  t.session_count := (p_state ->> 'session_count')::int;
  t.remaining_seconds := (p_state ->> 'remaining_seconds')::int;
  t.focus_minutes := (p_state ->> 'focus_minutes')::int;
  t.short_break_minutes := (p_state ->> 'short_break_minutes')::int;
  t.long_break_minutes := (p_state ->> 'long_break_minutes')::int;
  t.auto_start_breaks := (p_state ->> 'auto_start_breaks')::boolean;
  t.streak_minutes := (p_state ->> 'streak_minutes')::int;
  t.ends_at := case when t.status = 'running'
    then moment + make_interval(secs => (p_state ->> 'seconds_left')::float8) end;
  t.focus_started_at := case when t.status = 'running' and t.phase = 'focus'
    then moment - make_interval(secs => coalesce((p_state ->> 'focus_elapsed')::float8, 0)) end;

  t.revision := t.revision + 1;
  -- Save first so the table's checks run on what was sent.
  t := pomodoro.save(t);
  return pomodoro.reply(pomodoro.save(pomodoro.settle(t)), true);
end
$$;

-- Adds to the history. Safe to send again if the reply got lost.
--   p_entries:   [{"id", "day", "seconds", "sessions"}]  time changed by hand
--   p_spans:     [{"started_ago", "ended_ago"}]          time on the timer, in seconds ago
--   p_completed: [seconds ago]                           focus sessions that ran to the end
create function public.focus_log(
  p_token text, p_entries jsonb default '[]', p_spans jsonb default '[]', p_completed jsonb default '[]'
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
  moment timestamptz;
  item jsonb;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
  moment := clock_timestamp();

  insert into pomodoro.focus_entries (id, day, seconds, sessions)
  select e.id, e.day, e.seconds, coalesce(e.sessions, 0)
  from jsonb_to_recordset(p_entries) as e (id uuid, day date, seconds int, sessions int)
  on conflict (id) do nothing;

  for item in select * from jsonb_array_elements(p_spans) loop
    if (item ->> 'started_ago')::float8 - (item ->> 'ended_ago')::float8 > 7260 then
      raise exception 'Span is too long' using errcode = '22023';
    end if;
    perform pomodoro.add_span(
      moment - make_interval(secs => (item ->> 'started_ago')::float8),
      moment - make_interval(secs => greatest(0, (item ->> 'ended_ago')::float8))
    );
  end loop;

  for item in select * from jsonb_array_elements(p_completed) loop
    perform pomodoro.add_completed(moment - make_interval(secs => (item #>> '{}')::float8));
  end loop;

  t.focus_revision := t.focus_revision + 1;
  perform pomodoro.save(t);
end
$$;

-- Focus seconds per day for the last year, with days as they fall in the device's time zone.
-- A running session isn't included; focus_elapsed says how long it has been going.
create function public.focus_get(p_token text, p_zone text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
  today date := (now() at time zone p_zone)::date;
  days jsonb;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();

  select coalesce(jsonb_object_agg(day, total), '{}') into days from (
    select day, floor(sum(seconds))::int as total from (
      select day, seconds::numeric from pomodoro.focus_entries
      union all
      -- A span over midnight is split between its days.
      select d::date, extract(epoch from
        least(s.ended_at, (d + interval '1 day') at time zone p_zone)
        - greatest(s.started_at, d at time zone p_zone))
      from pomodoro.focus_spans s
      cross join lateral generate_series(
        date_trunc('day', s.started_at at time zone p_zone),
        s.ended_at at time zone p_zone,
        interval '1 day'
      ) d
    ) parts
    where day > today - 366
    group by day
  ) totals
  where total > 0;

  return jsonb_build_object(
    'history_id', (select history_id from pomodoro.access),
    'focus_revision', t.focus_revision,
    'today', today,
    'days', days,
    'sessions_today',
      (select count(*) from pomodoro.focus_completed where (ended_at at time zone p_zone)::date = today)
      + (select coalesce(sum(sessions), 0) from pomodoro.focus_entries where day = today)
  );
end
$$;

revoke execute on all functions in schema pomodoro from public;
revoke execute on function public.timer_command(text, text, bigint) from public;
revoke execute on function public.timer_options(text, jsonb) from public;
revoke execute on function public.focus_log(text, jsonb, jsonb, jsonb) from public;
revoke execute on function public.focus_get(text, text) from public;
grant execute on function public.timer_command(text, text, bigint) to anon;
grant execute on function public.timer_options(text, jsonb) to anon;
grant execute on function public.focus_log(text, jsonb, jsonb, jsonb) to anon;
grant execute on function public.focus_get(text, text) to anon;
