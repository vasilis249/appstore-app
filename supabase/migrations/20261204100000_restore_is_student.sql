-- Found live 2026-12-04: private.is_student had been replaced outside the migrations (not from this repo) by a version
-- that also demanded a private.student_emails row with verified_at and an open university, and had lost the admin
-- bypass and the student_gate flag. Accounts verified without an academic code (made by an admin in SQL) and admins
-- whose own address row is missing were then refused everywhere (not_student: no feed, courses, search, profile
-- counts). Back to the student-gate definition: the verification columns of a profile can only be set by the code
-- checks (verify_student_code / claim_student_email) or by an admin in SQL, so a verified profile is enough.
CREATE OR REPLACE FUNCTION private.is_student(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_user IS NOT NULL AND (
    NOT coalesce((SELECT enabled FROM private.app_flags WHERE key = 'student_gate'), true)
    OR private.is_admin(p_user)
    OR EXISTS (SELECT 1 FROM public.profiles WHERE id = p_user AND university_id IS NOT NULL AND NOT disabled))
$$;
REVOKE EXECUTE ON FUNCTION private.is_student(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.is_student(uuid) TO authenticated;
