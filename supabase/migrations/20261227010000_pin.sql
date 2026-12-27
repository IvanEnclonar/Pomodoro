-- One timer for one person, opened with a PIN instead of an account.
--
-- The right PIN gives a device a long random token, which it sends with every call. The PIN
-- itself is short, so what protects it is the limit on wrong guesses in timer_unlock.
--
-- Set or change the PIN from the SQL editor (this also locks every device out):
--   select pomodoro.set_pin('1234');

-- The timer no longer belongs to a user, and nobody reads the table directly.
drop policy "Read own timer" on public.timers;
revoke all on public.timers from anon, authenticated;
alter publication supabase_realtime drop table public.timers;
alter table public.timers drop column user_id;
alter table public.timers add column id boolean primary key default true check (id);

drop function public.timer_get();
drop function public.timer_command(text, bigint, int);
drop function public.timer_put(jsonb, bigint);

create table pomodoro.access (
  id boolean primary key default true check (id),
  salt text,
  pin_hash bytea,
  failures int not null default 0,
  locked_until timestamptz,
  -- Hard-to-guess name of the live update channel.
  channel text not null default gen_random_uuid()::text
);
insert into pomodoro.access default values;

create table pomodoro.devices (
  token_hash bytea primary key,
  created_at timestamptz not null default now()
);

create function pomodoro.digest(value text) returns bytea
language sql immutable set search_path = ''
as $$ select sha256(convert_to(value, 'UTF8')) $$;

create function pomodoro.set_pin(p_pin text) returns void
language plpgsql set search_path = ''
as $$
declare
  new_salt text := gen_random_uuid()::text;
begin
  if p_pin is null or p_pin !~ '^[0-9]{4,12}$' then
    raise exception 'The PIN must be 4 to 12 digits' using errcode = '22023';
  end if;
  update pomodoro.access set
    salt = new_salt,
    pin_hash = pomodoro.digest(new_salt || p_pin),
    failures = 0,
    locked_until = null,
    channel = gen_random_uuid()::text;
  delete from pomodoro.devices where true;
end
$$;

-- Stops with HTTP 401 unless the token belongs to an unlocked device.
create function pomodoro.check_token(p_token text) returns void
language plpgsql stable set search_path = ''
as $$
begin
  if p_token is null or not exists (
    select 1 from pomodoro.devices where token_hash = pomodoro.digest(p_token)
  ) then
    raise exception 'Enter your PIN' using errcode = 'PT401';
  end if;
end
$$;

create or replace function pomodoro.lock_own() returns public.timers
language plpgsql set search_path = ''
as $$
declare
  t public.timers;
  before bigint;
begin
  insert into public.timers default values on conflict do nothing;
  select * into t from public.timers for update;
  before := t.revision;
  t := pomodoro.settle(t);
  if t.revision <> before then
    t := pomodoro.save(t);
  end if;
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
  select to_jsonb(t) - 'id'
    || jsonb_build_object(
      'accepted', accepted,
      'seconds_left', extract(epoch from t.ends_at - clock_timestamp()),
      'channel', (select channel from pomodoro.access)
    )
$$;

-- Trades the PIN for a device token. After five wrong tries in a row each further one locks
-- the PIN for longer: 1 minute, 2, 4, up to a day. Unlocked devices aren't affected.
-- Failures are returned, not raised, because raising would undo the count.
create function public.timer_unlock(p_pin text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a pomodoro.access;
  token text;
begin
  select * into a from pomodoro.access for update;
  if a.pin_hash is null then
    return jsonb_build_object('error', 'no_pin');
  end if;
  if a.locked_until > clock_timestamp() then
    return jsonb_build_object(
      'error', 'locked',
      'retry_after', ceil(extract(epoch from a.locked_until - clock_timestamp()))
    );
  end if;

  if p_pin is null or pomodoro.digest(a.salt || p_pin) <> a.pin_hash then
    a.failures := a.failures + 1;
    if a.failures >= 5 then
      a.locked_until := clock_timestamp()
        + least(interval '1 minute' * 2 ^ least(a.failures - 5, 11), interval '1 day');
    end if;
    update pomodoro.access set failures = a.failures, locked_until = a.locked_until where id;
    return jsonb_build_object('error', 'wrong_pin');
  end if;

  update pomodoro.access set failures = 0, locked_until = null where id;
  token := gen_random_uuid()::text || gen_random_uuid()::text;
  insert into pomodoro.devices (token_hash) values (pomodoro.digest(token));
  return jsonb_build_object('token', token);
end
$$;

-- Forgets this device.
create function public.timer_lock(p_token text) returns void
language sql security definer set search_path = ''
as $$ delete from pomodoro.devices where token_hash = pomodoro.digest(p_token) $$;

create function public.timer_get(p_token text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
begin
  perform pomodoro.check_token(p_token);
  select * into t from public.timers;
  if not found or (t.status = 'running' and t.ends_at <= clock_timestamp()) then
    t := pomodoro.lock_own();
  end if;
  return pomodoro.reply(t, true);
end
$$;

-- A button press: start, pause, stop, skip, or set_minutes (length of the current phase).
-- Pass the revision the device was showing: if the timer has moved on since, nothing
-- changes and the reply has accepted = false with the current state.
create function public.timer_command(p_token text, p_action text, p_revision bigint, p_minutes int default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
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
create function public.timer_put(p_token text, p_state jsonb, p_revision bigint) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  t public.timers;
begin
  perform pomodoro.check_token(p_token);
  t := pomodoro.lock_own();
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

revoke execute on all functions in schema pomodoro from public;
revoke execute on function public.timer_unlock(text) from public;
revoke execute on function public.timer_lock(text) from public;
revoke execute on function public.timer_get(text) from public;
revoke execute on function public.timer_command(text, text, bigint, int) from public;
revoke execute on function public.timer_put(text, jsonb, bigint) from public;
-- Callable with the public key, but useless without the PIN or a token.
grant execute on function public.timer_unlock(text) to anon;
grant execute on function public.timer_lock(text) to anon;
grant execute on function public.timer_get(text) to anon;
grant execute on function public.timer_command(text, text, bigint, int) to anon;
grant execute on function public.timer_put(text, jsonb, bigint) to anon;
