-- Stop pickup codes leaking to anyone who knows (or guesses) a phone
-- number. Written 2026-12-15, NOT yet applied to the live database.
--
-- The hole: get_reservations_by_phone() is executable by anon, has no
-- auth check, and returned id + pickup_code for every reservation on
-- the number. Qatar mobiles are 8 digits, so a stranger could look up
-- a number, read the code (or render the QR, which encodes the
-- reservation id) and collect someone else's food.
--
-- The same leak existed through customer accounts: the phone number on
-- a customer account is never verified (signup metadata, and the
-- customers row is self-updatable under RLS), and
-- get_my_reservation_history() returned every reservation on that
-- phone with its code. Signing up with someone else's number was
-- enough.
--
-- What changes:
--   1. get_reservations_by_phone() no longer returns id or
--      pickup_code. Item, vendor, quantity, pickup window, status and
--      created_at are still returned so people can check what they
--      booked. The code is shown from the booking device instead
--      (saved in localStorage at booking time, js/saved-pickups.js),
--      and a customer who lost both can be found by the vendor, who
--      is signed in and searches their own reservations by phone.
--   2. get_my_reservation_history() still returns full rows for
--      reservations linked to the account (customer_id = auth.uid()).
--      Rows matched only by the account's unverified phone come back
--      with id, pickup_code and customer_name set to null.
--      cancel_reservation() already required customer_id = auth.uid(),
--      so nothing about cancelling changes.
--   3. prune_reservation_attempts() loses anon/authenticated execute.
--      schema.sql already says it is meant to be cron-only, but the
--      live grants (Supabase default privileges) allowed anyone to
--      call it. pg_cron runs it as postgres, so the job is unaffected.
--
-- The RETURNS TABLE shape changes, so the function has to be dropped
-- and recreated; CREATE OR REPLACE can't change it. Wrapped in one
-- transaction so the lookup is never missing.

begin;

drop function if exists public.get_reservations_by_phone(text);

create function public.get_reservations_by_phone(p_phone text)
returns table(
  item_name text, vendor_name text, quantity integer,
  pickup_start timestamptz, pickup_end timestamptz,
  status text, created_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
declare
  normalized text;
begin
  normalized := normalize_qatar_phone(p_phone);
  if normalized is null then
    return;  -- invalid number: return zero rows, never an error that
             -- would confirm anything about stored data
  end if;

  -- Deliberately no id (the QR code encodes it) and no pickup_code:
  -- this function is public, so nothing it returns may be enough to
  -- collect the order.
  return query
    select r.item_name, r.vendor_name, r.quantity,
           r.pickup_start, r.pickup_end, r.status, r.created_at
    from reservations r
    where r.customer_phone = normalized
    order by r.created_at desc
    limit 50;
end;
$$;

revoke all on function public.get_reservations_by_phone(text) from public;
grant execute on function public.get_reservations_by_phone(text) to anon, authenticated;

create or replace function public.get_my_reservation_history()
returns setof reservations
language plpgsql
security definer
set search_path = public
as $$
declare
  v_phone text;
begin
  if auth.uid() is null then
    return;
  end if;

  select phone_number into v_phone
  from public.customers
  where id = auth.uid();

  -- Linked rows come back whole. Rows matched only by the account's
  -- phone number (never verified) come back without the id, the
  -- pickup code or the booker's name, the same as the public lookup.
  return query
    select
      case when r.customer_id = auth.uid() then r.id end,
      r.listing_id, r.vendor_id, r.vendor_name, r.item_name, r.price,
      case when r.customer_id = auth.uid() then r.customer_name end,
      r.customer_phone,
      case when r.customer_id = auth.uid() then r.pickup_code end,
      r.pickup_start, r.pickup_end, r.status, r.created_at, r.quantity,
      r.verified_at, r.customer_id
    from public.reservations r
    where r.customer_id = auth.uid()
       or (v_phone is not null and r.customer_phone = v_phone)
    order by r.created_at desc;
end;
$$;

revoke all on function public.get_my_reservation_history() from public, anon;
grant execute on function public.get_my_reservation_history() to authenticated;

revoke all on function public.prune_reservation_attempts() from public, anon, authenticated;

commit;
