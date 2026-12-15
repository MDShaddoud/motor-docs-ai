-- 002: Send an Emirates ID or driving licence with no readable expiry date to Needs review.
-- Fixes 2 false-Complete bugs found by eval/run_cases.py (missing expiry, non-ISO expiry).
-- Run in the Supabase SQL editor, then: NOTIFY pgrst, 'reload schema';

create or replace function public.flag_missing_expiry()
returns trigger
language plpgsql
as $$
begin
  if new.doc_type in ('Emirates ID', 'Driving licence')
     and coalesce(new.side, '') <> 'back'
     and new.expiry_date is null then
    new.readable := false;
  end if;
  return new;
end;
$$;

drop trigger if exists flag_missing_expiry on public.case_documents;

create trigger flag_missing_expiry
before insert on public.case_documents
for each row execute function public.flag_missing_expiry();

revoke all on function public.flag_missing_expiry() from public, anon, authenticated;