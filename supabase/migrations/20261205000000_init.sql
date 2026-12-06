-- Audit Report Tracker: one row per final audit report (latest version per company + FYE).
-- Nobody reads or writes this table directly from the browser. All access goes through the
-- "reports" edge function, which checks the caller is an approved CCTaxLab staff member.

create table if not exists public.audit_reports (
  id              text primary key,                       -- e.g. r_SALIENTHOMESSDNBHD_20260630
  company         text not null,
  fye             date,
  fy_folder       text,                                   -- "AUDITED REPORT - 2026" -> 2026
  saved_at        timestamptz,                            -- last-saved time of the PDF on the Z: drive
  file_name       text not null,
  source_path     text,                                   -- path under "7. FINAL AUDIT REPORT (UPDATE REVENUE)"
  storage_path    text,                                   -- object in the private bucket; null once removed
  status          text not null default 'pending'
                  check (status in ('pending', 'downloaded', 'not_cct_client')),
  action_by_id    uuid,                                   -- CCTaxLab auth user id
  action_by_email text,                                   -- CCTaxLab login
  action_by_name  text,
  action_at       timestamptz,
  restored_by_email text,                                 -- CCTaxLab admin who last restored it
  restored_by_name  text,
  restored_at       timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

comment on table public.audit_reports is
  'Final audit reports from Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE). '
  'Access only via the reports edge function (approved CCTaxLab staff).';

create index if not exists audit_reports_status_idx on public.audit_reports (status, saved_at desc);

-- Row level security on, with no policies: the anon and authenticated roles get nothing.
-- The edge function uses the service role.
alter table public.audit_reports enable row level security;
revoke all on public.audit_reports from anon, authenticated;
-- New projects do not grant table access to service_role by default; the edge function and sync script need it.
grant select, insert, update, delete on public.audit_reports to service_role;

create or replace function public.audit_reports_touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists audit_reports_touch on public.audit_reports;
create trigger audit_reports_touch before update on public.audit_reports
  for each row execute function public.audit_reports_touch();

-- Private bucket for the PDFs. No storage policies, so only the service role can read or write.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('audit-reports', 'audit-reports', false, 52428800, array['application/pdf'])
on conflict (id) do nothing;

-- 6 Dec 2026: audit working papers (AWPs) alongside final audit reports.
alter table public.audit_reports
  add column if not exists doc_type text not null default 'report'
    check (doc_type in ('report', 'awp')),
  add column if not exists source_root text;
drop index if exists audit_reports_status_idx;
create index if not exists audit_reports_type_status_idx on public.audit_reports (doc_type, status, saved_at desc);
-- AWPs may be Excel, Word, PDF or ZIP: allow any file type in the private bucket.
update storage.buckets set allowed_mime_types = null where id = 'audit-reports';
