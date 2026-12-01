-- ============================================================
-- 학부모 리포트 조회 시도 횟수 제한 (2026-12-01)
--
-- rpt_get_report(이름, 전화 뒷4)는 공개 키로 호출된다(학부모 로그인).
-- 횟수 제한이 없으면 이름만 알 때 뒷 4자리 1만 가지를 몇 분 안에 대입해
-- 학교·학년·좌석·출결을 볼 수 있었다.
--
-- 규칙: 같은 이름으로 24시간 안에 10번 틀리면, 그 이름은 24시간이 지날 때까지 조회 불가.
--   - 잠긴 동안에는 맞는 번호도 거부한다(그래야 대입이 끝까지 막힌다).
--   - 거부는 오류(TOO_MANY_ATTEMPTS)로 돌려준다 → 화면은 "잠시 후 다시 시도해 주세요".
--   - 이름은 md5로만 저장한다(실패 기록에 실명을 남기지 않음).
-- 함수 본문은 2026-12-01 운영 정의(phones·profile 포함)를 그대로 옮기고 제한만 더했다.
-- 롤백: 이 파일의 함수 정의에서 제한 블록을 지우고 다시 실행 (테이블은 남겨도 무해)
-- ============================================================

create table if not exists public.rpt_report_failures (
  name_hash text not null,
  failed_at timestamptz not null default now()
);
create index if not exists rpt_report_failures_idx
  on public.rpt_report_failures (name_hash, failed_at);

-- 함수(SECURITY DEFINER)만 읽고 쓴다. 정책이 없으므로 공개 키로는 접근 불가
alter table public.rpt_report_failures enable row level security;
revoke all on public.rpt_report_failures from anon, authenticated;

create or replace function public.rpt_get_report(p_name text, p_phone4 text)
returns jsonb
language plpgsql
volatile            -- 실패 기록을 남기므로 stable에서 바꿈
security definer
set search_path = public
as $$
declare
  v_student public.rpt_students;
  v_meta public.rpt_meta;
  v_corr jsonb;
  v_hash text := md5(coalesce(p_name, ''));
  v_fails int;
begin
  select count(*) into v_fails from public.rpt_report_failures
    where name_hash = v_hash and failed_at > now() - interval '24 hours';
  if v_fails >= 10 then
    raise exception 'TOO_MANY_ATTEMPTS' using errcode = 'P0001';
  end if;

  select * into v_student from public.rpt_students
    where name = p_name and (phone4 = p_phone4 or phones ? p_phone4)
    limit 1;
  if not found then
    insert into public.rpt_report_failures (name_hash) values (v_hash);
    delete from public.rpt_report_failures where failed_at < now() - interval '2 days';
    return null;   -- 불일치 (어느 쪽이 틀렸는지 노출하지 않음)
  end if;

  select * into v_meta from public.rpt_meta where id = 1;

  select coalesce(jsonb_object_agg(c.date, c.payload), '{}'::jsonb) into v_corr
    from public.rpt_corrections c where c.student_key = v_student.key;

  return jsonb_build_object(
    'student', jsonb_build_object(
      'key', v_student.key, 'name', v_student.name,
      'phoneLast4', v_student.phone4, 'seat', v_student.seat,
      'profile', jsonb_build_object(
        'grade',      v_student.profile ->> 'grade',
        'school',     v_student.profile ->> 'school',
        'status',     v_student.profile ->> 'status',
        'enrolledAt', v_student.profile ->> 'enrolledAt'
      ),
      'months', coalesce(v_student.data -> 'months', '{}'::jsonb)
    ),
    'months', coalesce(v_meta.months, '[]'::jsonb),
    'openDays', coalesce(v_meta.open_days, '{}'::jsonb),
    'classAverages', coalesce(v_meta.class_averages, '{}'::jsonb),
    'corrections', v_corr
  );
end;
$$;

grant execute on function public.rpt_get_report(text, text) to anon, authenticated;
