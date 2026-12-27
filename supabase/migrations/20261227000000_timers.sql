-- One timer per signed-in user, shared by every device.
--
-- A running timer is stored as the moment it ends, so nothing has to be awake to count
-- it down. Finished sessions are moved on the next time any device asks ("settling").
-- Devices can read their own row but only change it through the functions below.

create table public.timers (
  user_id uuid primary key references auth.users (id) on delete cascade,
  status text not null default 'stopped' check (status in ('stopped', 'running', 'paused')),
  phase text not null default 'focus' check (phase in ('focus', 'shortBreak', 'longBreak')),
  session_count int not null default 0 check (session_count >= 0),
  -- Time left while stopped or paused. While running, use ends_at instead.
  remaining_seconds int not null default 1500 check (remaining_seconds between 0 and 7200),
  ends_at timestamptz,
  focus_minutes int not null default 25 check (focus_minutes between 1 and 120),
  short_break_minutes int not null default 5 check (short_break_minutes between 1 and 30),
  long_break_minutes int not null default 15 check (long_break_minutes between 1 and 60),
  auto_start_breaks boolean not null default false,
  -- Goes up with every change, so a device acting on an old state can be turned away.
  revision bigint not null default 0,
  updated_at timestamptz not null default now(),
  check ((status = 'running') = (ends_at is not null))
);

alter table public.timers enable row level security;

create policy "Read own timer" on public.timers
  for select to authenticated
  using ((select auth.uid()) = user_id);

revoke all on public.timers from anon, authenticated;
grant select on public.timers to authenticated;

-- Live updates for the web page.
alter publication supabase_realtime add table public.timers;

-- Internal helpers live outside the exposed "public" schema.
create schema if not exists pomodoro;
revoke all on schema pomodoro from public;

create function pomodoro.phase_seconds(t public.timers) returns int
language sql immutable set search_path = ''
as $$
  select 60 * case t.phase
    when 'focus' then t.focus_minutes
    when 'shortBreak' then t.short_break_minutes
    else t.long_break_minutes
  end
$$;

-- Moves to the next phase, stopped at its full length. Every fourth break is a long one.
create function pomodoro.next_phase(t public.timers) returns public.timers
language plpgsql immutable set search_path = ''
as $$
begin
  if t.phase = 'focus' then
    t.session_count := t.session_count + 1;
    t.phase := case when t.session_count % 4 = 0 then 'longBreak' else 'shortBreak' end;
  else
    t.phase := 'focus';
  end if;
  t.status := 'stopped';
  t.ends_at := null;
  t.remaining_seconds := pomodoro.phase_seconds(t);
  return t;
end
$$;

-- Starts the break that `t` has just moved to, if breaks start by themselves.
create function pomodoro.auto_start(t public.timers, started_at timestamptz) returns public.timers
language plpgsql immutable set search_path = ''
as $$
begin
  if t.auto_start_breaks and t.phase <> 'focus' then
    t.status := 'running';
    t.ends_at := started_at + make_interval(secs => t.remaining_seconds);
  end if;
  return t;
end
$$;

-- Finishes any session whose end has passed. A break that starts by itself begins when
-- the focus session ended, not when somebody noticed.
create function pomodoro.settle(t public.timers) returns public.timers
language plpgsql set search_path = ''
as $$
declare
  ended timestamptz;
begin
  while t.status = 'running' and t.ends_at <= clock_timestamp() loop
    ended := t.ends_at;
    t := pomodoro.auto_start(pomodoro.next_phase(t), ended);
    t.revision := t.revision + 1;
  end loop;
  return t;
end
$$;

create function pomodoro.save(t public.timers) returns public.timers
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
    revision = t.revision,
    updated_at = t.updated_at
  where user_id = t.user_id;
  return t;
end
$$;

-- The caller's settled timer, locked for changing, created on first use.
create function pomodoro.lock_own() returns public.timers
language plpgsql set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  t public.timers;
  before bigint;
begin
  if uid is null then
    raise exception 'Not signed in' using errcode = '42501';
  end if;
  insert into public.timers (user_id) values (uid) on conflict do nothing;
  select * into t from public.timers where user_id = uid for update;
  before := t.revision;
  t := pomodoro.settle(t);
  if t.revision <> before then
    t := pomodoro.save(t);
  end if;
  return t;
end
$$;

-- What every call returns. Running time goes out as `seconds_left` rather than a time of
-- day, so it's right even on a device whose clock is off.
create function pomodoro.reply(t public.timers, accepted boolean) returns jsonb
language sql set search_path = ''
as $$
  select to_jsonb(t) - 'user_id'
    || jsonb_build_object(
      'accepted', accepted,
      'seconds_left', extract(epoch from t.ends_at - clock_timestamp())
    )
$$;

-- The current timer. Devices poll this, so it only writes when there is something to settle.
create function public.timer_get() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
begin
  select * into t from public.timers where user_id = auth.uid();
  if not found or (t.status = 'running' and t.ends_at <= clock_timestamp()) then
    t := pomodoro.lock_own();
  end if;
  return pomodoro.reply(t, true);
end
$$;

-- A button press: start, pause, stop, skip, or set_minutes (length of the current phase).
-- Pass the revision the device was showing: if the timer has moved on since, nothing
-- changes and the reply has accepted = false with the current state.
create function public.timer_command(p_action text, p_revision bigint, p_minutes int default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers := pomodoro.lock_own();
begin
  if p_revision is distinct from t.revision then
    return pomodoro.reply(t, false);
  end if;

  case p_action
    when 'start' then
      if t.status = 'running' then return pomodoro.reply(t, true); end if;
      if t.status = 'stopped' then t.remaining_seconds := pomodoro.phase_seconds(t); end if;
      t.status := 'running';
      t.ends_at := clock_timestamp() + make_interval(secs => t.remaining_seconds);
    when 'pause' then
      if t.status <> 'running' then return pomodoro.reply(t, true); end if;
      t.remaining_seconds := ceil(extract(epoch from t.ends_at - clock_timestamp()));
      t.status := 'paused';
      t.ends_at := null;
    when 'stop' then
      t.status := 'stopped';
      t.ends_at := null;
      t.remaining_seconds := pomodoro.phase_seconds(t);
    when 'skip' then
      t := pomodoro.auto_start(pomodoro.next_phase(t), clock_timestamp());
    when 'set_minutes' then
      if p_minutes is null then
        raise exception 'p_minutes is required' using errcode = '22023';
      end if;
      if t.phase = 'focus' then t.focus_minutes := p_minutes;
      elsif t.phase = 'shortBreak' then t.short_break_minutes := p_minutes;
      else t.long_break_minutes := p_minutes;
      end if;
      if t.status = 'stopped' then t.remaining_seconds := pomodoro.phase_seconds(t); end if;
    else
      raise exception 'Unknown action: %', p_action using errcode = '22023';
  end case;

  t.revision := t.revision + 1;
  return pomodoro.reply(pomodoro.save(t), true);
end
$$;

-- Replaces the whole timer. The Mac app keeps working offline, then sends its state here.
-- Same revision rule as timer_command.
create function public.timer_put(p_state jsonb, p_revision bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers := pomodoro.lock_own();
begin
  if p_revision is distinct from t.revision then
    return pomodoro.reply(t, false);
  end if;

  t.status := p_state ->> 'status';
  t.phase := p_state ->> 'phase';
  t.session_count := (p_state ->> 'session_count')::int;
  t.remaining_seconds := (p_state ->> 'remaining_seconds')::int;
  t.focus_minutes := (p_state ->> 'focus_minutes')::int;
  t.short_break_minutes := (p_state ->> 'short_break_minutes')::int;
  t.long_break_minutes := (p_state ->> 'long_break_minutes')::int;
  t.auto_start_breaks := (p_state ->> 'auto_start_breaks')::boolean;
  if (p_state ->> 'seconds_left')::float8 > 7200 then
    raise exception 'seconds_left is too long' using errcode = '22023';
  end if;
  t.ends_at := case when t.status = 'running'
    then clock_timestamp() + make_interval(secs => (p_state ->> 'seconds_left')::float8) end;

  t.revision := t.revision + 1;
  -- Save first so the table's checks run on what was sent.
  t := pomodoro.save(t);
  return pomodoro.reply(pomodoro.save(pomodoro.settle(t)), true);
end
$$;

-- Functions are callable by everyone unless told otherwise.
revoke execute on all functions in schema pomodoro from public;
revoke execute on function public.timer_get() from public, anon;
revoke execute on function public.timer_command(text, bigint, int) from public, anon;
revoke execute on function public.timer_put(jsonb, bigint) from public, anon;
grant execute on function public.timer_get() to authenticated;
grant execute on function public.timer_command(text, bigint, int) to authenticated;
grant execute on function public.timer_put(jsonb, bigint) to authenticated;
