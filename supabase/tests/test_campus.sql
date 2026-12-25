-- Campus identity: academic address → code → verified student of that university; school and year.
\set ON_ERROR_STOP 0
\set QUIET on
UPDATE private.app_flags SET enabled = false WHERE key = 'student_gate'; -- these checks predate the student gate (test_gate.sql covers it)
UPDATE public.sections SET hidden = false; -- these checks still post into the general sections (hidden since student-news)
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'anna@x', '{"full_name":"Anna"}'),
  ('00000000-0000-0000-0000-00000000000b', 'bob@x', '{"full_name":"Bob"}');

CREATE FUNCTION pg_temp.as_user(u text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', u, false);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, false); END $$;
CREATE FUNCTION pg_temp.ok(label text, cond boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN RAISE NOTICE '% %', CASE WHEN coalesce(cond, false) THEN 'PASS' ELSE 'FAIL' END, label; END $$;
CREATE FUNCTION pg_temp.fails(stmt text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE stmt; RETURN false; EXCEPTION WHEN OTHERS THEN RETURN true; END $$;
CREATE FUNCTION pg_temp.err(stmt text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE stmt; RETURN 'none'; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END $$;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA pg_temp TO authenticated, anon, service_role;

\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''

-- 01 data + address matching
SELECT pg_temp.ok('01a NTUA with its nine schools', (SELECT count(*) FROM public.departments WHERE university_id = 'ntua') = 9);
SELECT pg_temp.ok('01b @ntua.gr and any @<sub>.ntua.gr, nothing else',
  private.university_for_email('el19001@mail.ntua.gr') = 'ntua' AND private.university_for_email(' X@NTUA.GR ') = 'ntua'
  AND private.university_for_email('a@ece.ntua.gr') = 'ntua'
  AND private.university_for_email('a@gmail.com') IS NULL AND private.university_for_email('a@notntua.gr') IS NULL
  AND private.university_for_email('a@ntua.gr.evil.com') IS NULL AND private.university_for_email('ntua.gr') IS NULL);

-- 02 only the Worker (service role) issues codes
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT pg_temp.ok('02a users cannot issue codes', pg_temp.fails(format($$SELECT public.student_code_issue(%L, 'el1@mail.ntua.gr', '123456')$$, :A))
  AND pg_temp.fails(format($$SELECT private.student_code_issue(%L, 'el1@mail.ntua.gr', '123456')$$, :A)));
SELECT pg_temp.ok('02b nor change their own campus fields', pg_temp.fails($$UPDATE public.profiles SET university_id = 'ntua', student_verified_at = now() WHERE id = auth.uid()$$)
  AND pg_temp.fails('SELECT * FROM private.student_codes'));
RESET ROLE; SET ROLE service_role;
SELECT pg_temp.ok('02c non-academic address refused', pg_temp.err(format($$SELECT public.student_code_issue(%L, 'anna@gmail.com', '123456')$$, :A)) = 'not_academic');
SELECT public.student_code_issue(:A, 'El19001@Mail.NTUA.gr', '482913') AS uni \gset
SELECT pg_temp.ok('02d code issued for NTUA', :'uni' = 'ntua');
RESET ROLE;
SELECT pg_temp.ok('02e only hashes are stored', (SELECT code_hash <> '482913' AND email_hash NOT LIKE '%ntua%' FROM private.student_codes WHERE user_id = :A));

-- 03 typing the code
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT pg_temp.ok('03a wrong code counts a try', public.verify_student_code('000000') = 'bad_code');
RESET ROLE;
SELECT pg_temp.ok('03b (attempt stored)', (SELECT attempts FROM private.student_codes WHERE user_id = :A) = 1);
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT public.verify_student_code(' 482913 ') AS res \gset
SELECT pg_temp.ok('03c right code → verified NTUA student', :'res' = 'ok'
  AND (SELECT university_id = 'ntua' AND student_verified_at IS NOT NULL FROM public.profiles WHERE id = auth.uid()));
SELECT pg_temp.ok('03d the code is used up', public.verify_student_code('482913') = 'no_code');
SELECT public.set_student_info('ntua-ece', 3);
SELECT pg_temp.ok('03e school and year', (SELECT department_id = 'ntua-ece' AND study_year = 3 FROM public.profiles WHERE id = auth.uid()));
SELECT pg_temp.ok('03f no school of another university, no year past the school''s (6th at ΕΜΠ, 7 is no code)',
  pg_temp.fails($$SELECT public.set_student_info('uoa-law', 1)$$) AND pg_temp.fails($$SELECT public.set_student_info('ntua-ece', 6)$$)
  AND pg_temp.fails($$SELECT public.set_student_info('ntua-ece', 7)$$));
RESET ROLE;

-- 04 one address, one account; limits
SET ROLE service_role;
SELECT pg_temp.ok('04a a code still goes to an address another account holds (the code proves the mailbox)',
  pg_temp.err(format($$SELECT public.student_code_issue(%L, 'el19001@mail.ntua.gr', '111111')$$, :B)) = 'none');
SELECT public.student_code_issue(:B, 'el19002@mail.ntua.gr', '111111');
SELECT public.student_code_issue(:B, 'el19002@mail.ntua.gr', '111112');
SELECT public.student_code_issue(:B, 'el19002@mail.ntua.gr', '111113');
SELECT public.student_code_issue(:B, 'el19002@mail.ntua.gr', '111114');
SELECT public.student_code_issue(:B, 'el19002@mail.ntua.gr', '111115');
SELECT pg_temp.ok('04b the latest code replaces the earlier ones; 5 per hour',
  pg_temp.err(format($$SELECT public.student_code_issue(%L, 'el19002@mail.ntua.gr', '111116')$$, :B)) = 'too_many');
RESET ROLE;
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('04c an older code no longer works', public.verify_student_code('111111') = 'bad_code');
SELECT public.verify_student_code('000001'); SELECT public.verify_student_code('000002');
SELECT public.verify_student_code('000003'); SELECT public.verify_student_code('000004');
SELECT pg_temp.ok('04d after 5 wrong tries even the right code is refused', public.verify_student_code('111115') = 'too_many');
SELECT pg_temp.ok('04e unverified: no school', pg_temp.fails($$SELECT public.set_student_info('ntua-ece', 1)$$));
RESET ROLE;
UPDATE private.student_codes SET expires_at = now() - interval '1 minute', attempts = 0 WHERE user_id = :B;
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('04f expired code', public.verify_student_code('111115') = 'expired');
RESET ROLE;

-- 05 visible to others, removable
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('05a others see the school on the profile',
  (SELECT university_id = 'ntua' AND department_id = 'ntua-ece' FROM public.profiles WHERE id = :A)
  AND (SELECT short_el FROM public.departments WHERE id = 'ntua-ece') = 'ΗΜΜΥ');
RESET ROLE; SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT public.clear_student_identity();
SELECT pg_temp.ok('05b clearing removes it all', (SELECT university_id IS NULL AND department_id IS NULL AND study_year IS NULL FROM public.profiles WHERE id = auth.uid()));
RESET ROLE;
SELECT pg_temp.ok('05c ... the address hash too (it can be used again)', NOT EXISTS (SELECT 1 FROM private.student_emails WHERE user_id = :A));
SET ROLE anon;
-- (since the 3-step sign-up the university list is public: 14g; student data stays private)
SELECT pg_temp.ok('05d anon sees no student data', pg_temp.fails('SELECT * FROM private.student_emails')
  AND pg_temp.fails('SELECT * FROM private.student_codes'));
RESET ROLE;

-- 06 campus voices: only students of that university hear them; nowhere else
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES ('00000000-0000-0000-0000-00000000000c', 'chris@x', '{"full_name":"Chris"}');
\set C '''00000000-0000-0000-0000-00000000000c'''
UPDATE public.profiles SET university_id = 'ntua', student_verified_at = now(), department_id = 'ntua-ece' WHERE id IN (:A, :B);
INSERT INTO private.admins (user_id) VALUES (:A);
INSERT INTO public.follows (follower_id, followee_id) VALUES (:C, :A), (:B, :A);
INSERT INTO storage.objects (bucket_id, name) VALUES
  ('voices', '00000000-0000-0000-0000-00000000000a/c1.m4a'), ('voices', '00000000-0000-0000-0000-00000000000a/c2.m4a'),
  ('voices', '00000000-0000-0000-0000-00000000000b/c3.m4a'), ('voices', '00000000-0000-0000-0000-00000000000b/c4.m4a'),
  ('voices', '00000000-0000-0000-0000-00000000000c/c5.m4a'), ('voices', '00000000-0000-0000-0000-00000000000c/c6.m4a');
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT public.create_post(p_section := 'exams', p_title := 'Ανάλυση ΙΙ tips', p_path := '00000000-0000-0000-0000-00000000000a/c1.m4a',
  p_mime := 'audio/mp4', p_duration_ms := 3000, p_campus := true) AS cv \gset
SELECT pg_temp.ok('06a campus voice in a student section',
  (SELECT university_id = 'ntua' AND section_id = 'exams' FROM public.posts WHERE id = :'cv'));
SELECT pg_temp.ok('06b sections must match (no Tech on campus, no Εξεταστική outside)',
  pg_temp.err($$SELECT public.create_post(p_section := 'tech', p_path := '00000000-0000-0000-0000-00000000000a/c2.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000, p_campus := true)$$) = 'bad_section'
  AND pg_temp.err($$SELECT public.create_post(p_section := 'exams', p_path := '00000000-0000-0000-0000-00000000000a/c2.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000)$$) = 'bad_section');
SELECT public.create_post(p_path := '00000000-0000-0000-0000-00000000000a/c2.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000, p_campus := true) AS cv2 \gset
SELECT pg_temp.ok('06c a campus voice without a section is fine', (SELECT university_id = 'ntua' AND section_id IS NULL FROM public.posts WHERE id = :'cv2'));
RESET ROLE; SELECT pg_temp.as_user(:C); SET ROLE authenticated;
SELECT pg_temp.ok('06d not a student: no campus voice', pg_temp.err($$SELECT public.create_post(p_path := '00000000-0000-0000-0000-00000000000c/c5.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000, p_campus := true)$$) = 'not_verified');
SELECT pg_temp.ok('06e outsiders can''t see, open, like, reply or repost it',
  NOT EXISTS (SELECT 1 FROM public.feed_posts('campus')) AND NOT EXISTS (SELECT 1 FROM public.feed_posts('one', p_parent := :'cv'))
  AND NOT EXISTS (SELECT 1 FROM public.feed_posts('author', p_author := :A) WHERE post_id = :'cv')
  AND NOT EXISTS (SELECT 1 FROM public.posts WHERE id = :'cv')
  AND pg_temp.fails(format('SELECT public.like_post(%L)', :'cv'))
  AND pg_temp.fails(format($$SELECT public.create_post(p_reply_to := %L, p_path := '00000000-0000-0000-0000-00000000000c/c5.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000)$$, :'cv')));
SELECT pg_temp.ok('06f ... and profile counts skip it', (SELECT posts FROM public.profile_stats(:A)) = 0);
RESET ROLE; SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('06g classmates hear it in Campus (and by section), with the author''s school',
  (SELECT count(*) FROM public.feed_posts('campus')) = 2
  AND (SELECT count(*) FROM public.feed_posts('campus', p_section := 'exams')) = 1
  AND (SELECT author_university_id = 'ntua' AND author_department_id = 'ntua-ece' AND university_id = 'ntua'
       FROM public.feed_posts('campus', p_section := 'exams')));
SELECT pg_temp.ok('06h campus voices stay out of every other feed',
  NOT EXISTS (SELECT 1 FROM public.feed_posts('all', p_limit := 50) WHERE university_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM public.feed_posts('foryou', p_limit := 50) WHERE university_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM public.feed_posts('news', p_limit := 50) WHERE university_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM public.feed_posts('personal', p_limit := 50) WHERE university_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM public.feed_posts('following', p_limit := 50) WHERE university_id IS NOT NULL));
SELECT public.create_post(p_reply_to := :'cv', p_path := '00000000-0000-0000-0000-00000000000b/c3.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000) AS cr \gset
SELECT pg_temp.ok('06i replies stay on campus; no repost / quote out of it',
  (SELECT university_id = 'ntua' FROM public.posts WHERE id = :'cr')
  AND pg_temp.fails(format('SELECT public.create_post(p_repost_of := %L)', :'cv'))
  AND pg_temp.fails(format($$SELECT public.create_post(p_repost_of := %L, p_path := '00000000-0000-0000-0000-00000000000b/c4.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000)$$, :'cv')));
RESET ROLE;

-- 07 campus topics, topic of the day, university RSS
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT public.admin_create_topic('courses', 'Ποιο μάθημα σε έκοψε;', p_daily_date := private.current_moment(), p_university := 'ntua') AS ct \gset
SELECT pg_temp.ok('07a admin: a campus topic needs a student section', pg_temp.fails($$SELECT public.admin_create_topic('tech', 'Λάθος ενότητα', p_university := 'ntua')$$)
  AND pg_temp.fails($$SELECT public.admin_create_topic('exams', 'Λάθος ενότητα')$$));
SELECT public.admin_create_topic('tech', 'Γενικό θέμα της ημέρας', p_daily_date := private.current_moment()) AS gt \gset
RESET ROLE; SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('07b the campus has its own topic of the day, first; the global one stays global',
  (SELECT id FROM public.campus_topics(p_limit := 1)) = :'ct' AND (SELECT is_daily FROM public.campus_topics(p_limit := 1))
  AND (SELECT topic_id FROM public.today()) = :'gt'
  AND NOT EXISTS (SELECT 1 FROM public.news_topics(p_limit := 50) WHERE id = :'ct')
  AND NOT EXISTS (SELECT 1 FROM public.trending_topics(p_limit := 50) WHERE id = :'ct'));
SELECT public.create_post(p_topic := :'ct', p_path := '00000000-0000-0000-0000-00000000000b/c4.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000) AS tv \gset
SELECT pg_temp.ok('07c a voice on a campus topic is a campus voice', (SELECT university_id = 'ntua' AND section_id = 'courses' FROM public.posts WHERE id = :'tv'));
RESET ROLE; SELECT pg_temp.as_user(:C); SET ROLE authenticated;
SELECT pg_temp.ok('07d outsiders: no campus topics, can''t speak on them',
  NOT EXISTS (SELECT 1 FROM public.topics WHERE id = :'ct') AND NOT EXISTS (SELECT 1 FROM public.campus_topics())
  AND pg_temp.err(format($$SELECT public.create_post(p_topic := %L, p_path := '00000000-0000-0000-0000-00000000000c/c6.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000)$$, :'ct')) = 'not_found');
RESET ROLE;
SELECT format($x$<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel><title>ΝΕΑ</title>
<item><title>Η Βραδιά του Ερευνητή 2026 στο ΕΜΠ</title><link>https://www.ntua.gr/el/news/item/5617</link><guid>ntua-5617</guid><pubDate>%1$s</pubDate>
  <description><![CDATA[<img src="https://www.ntua.gr/images/x.jpg" /> κείμενο]]></description></item>
</channel></rss>$x$, to_char(now() AT TIME ZONE 'UTC', 'Dy, DD Mon YYYY HH24:MI:SS') || ' +0000') AS ntua_rss \gset
SELECT private.ingest_feed_xml((SELECT id FROM private.news_feeds WHERE university_id = 'ntua' ORDER BY id LIMIT 1), :'ntua_rss', 2);
SELECT pg_temp.ok('07e university RSS → a campus news topic with its photo',
  (SELECT university_id = 'ntua' AND section_id = 'announcements' AND image_url = 'https://www.ntua.gr/images/x.jpg' FROM public.topics WHERE external_id = 'ntua-5617'));
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('07f students see it in campus topics and on News (their own university)',
  EXISTS (SELECT 1 FROM public.campus_topics(p_limit := 50) t JOIN public.topics x ON x.id = t.id WHERE x.external_id = 'ntua-5617')
  AND EXISTS (SELECT 1 FROM public.news_topics(p_limit := 50) WHERE title LIKE 'Η Βραδιά%'));
RESET ROLE;

-- 08 school and school-year groups follow the profile
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-00000000000d', 'dora@x', '{"full_name":"Dora"}'),
  ('00000000-0000-0000-0000-00000000000e', 'eli@x', '{"full_name":"Eli"}');
\set D '''00000000-0000-0000-0000-00000000000d'''
\set E '''00000000-0000-0000-0000-00000000000e'''
UPDATE public.profiles SET university_id = 'ntua', student_verified_at = now() WHERE id IN (:D, :E);
SELECT pg_temp.as_user(:D); SET ROLE authenticated;
SELECT public.set_student_info('ntua-civil', 2);
RESET ROLE;
SELECT pg_temp.ok('08a choosing school + year puts you in "Πολιτικοί" and "Πολιτικοί · 2ο έτος"',
  (SELECT array_agg(g.name ORDER BY g.name) FROM public.group_members m JOIN public.groups g ON g.id = m.group_id WHERE m.user_id = :D AND g.auto)
    = ARRAY['Πολιτικοί', 'Πολιτικοί · 2ο έτος']
  AND NOT EXISTS (SELECT 1 FROM public.group_members m JOIN public.groups g ON g.id = m.group_id WHERE g.auto AND m.role <> 'member'));
SELECT pg_temp.as_user(:E); SET ROLE authenticated;
SELECT public.set_student_info('ntua-civil', 4);
SELECT pg_temp.ok('08b a classmate joins the same school group (made once), their own year group',
  (SELECT count(*) FROM public.groups WHERE auto AND department_id = 'ntua-civil') = 3
  AND (SELECT members_count FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year IS NULL) = 2);
SELECT pg_temp.ok('08c auto groups are private, not in discover, no invites',
  (SELECT privacy FROM public.groups WHERE auto LIMIT 1) = 'private'
  AND NOT EXISTS (SELECT 1 FROM public.discover_groups() x JOIN public.groups g ON g.id = x.id WHERE g.auto)
  AND pg_temp.fails(format('SELECT public.invite_to_group(%L, %L)', (SELECT id FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year IS NULL), :D)));
SELECT public.leave_group((SELECT id FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year IS NULL));
SELECT pg_temp.ok('08d you can leave and come back (you still fit)',
  public.join_group((SELECT id FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year IS NULL)) = 'joined');
SELECT pg_temp.ok('08e ... but not into a year group that isn''t yours',
  pg_temp.fails(format('SELECT public.join_group(%L)', (SELECT id FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year = 2)))
  AND (SELECT NOT can_join AND auto FROM public.group_detail((SELECT id FROM public.groups WHERE auto AND department_id = 'ntua-civil' AND study_year = 2))));
SELECT public.set_student_info('ntua-arch', 4);
RESET ROLE;
SELECT pg_temp.ok('08f changing school moves you (out of Πολιτικοί, into Αρχιτέκτονες)',
  (SELECT array_agg(g.name ORDER BY g.name) FROM public.group_members m JOIN public.groups g ON g.id = m.group_id WHERE m.user_id = :E AND g.auto)
    = ARRAY['Αρχιτέκτονες', 'Αρχιτέκτονες · 4ο έτος']);
SELECT pg_temp.as_user(:E); SET ROLE authenticated;
SELECT public.clear_student_identity();
RESET ROLE;
SELECT pg_temp.ok('08g removing your student identity takes you out of them all',
  NOT EXISTS (SELECT 1 FROM public.group_members m JOIN public.groups g ON g.id = m.group_id WHERE m.user_id = :E AND g.auto)
  AND EXISTS (SELECT 1 FROM public.groups WHERE auto AND department_id = 'ntua-arch'));

-- 09 classmates first in suggestions
UPDATE public.profiles SET department_id = 'ntua-civil', study_year = 2 WHERE id = :B;
SELECT pg_temp.as_user(:D); SET ROLE authenticated;
SELECT pg_temp.ok('09a suggestions: same school + year first (classmate), then same campus',
  (SELECT id FROM public.suggested_people(5) LIMIT 1) = :B
  AND (SELECT reason FROM public.suggested_people(5) LIMIT 1) = 'classmate'
  AND EXISTS (SELECT 1 FROM public.suggested_people(10) WHERE id = :A AND reason = 'campus')
  AND EXISTS (SELECT 1 FROM public.suggested_people(10) WHERE id = :C AND reason IS NULL));
RESET ROLE;

-- 10 invites
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES ('00000000-0000-0000-0000-00000000000f', 'fay@x', '{"full_name":"Fay"}');
\set F '''00000000-0000-0000-0000-00000000000f'''
SELECT pg_temp.as_user(:D); SET ROLE authenticated;
SELECT code AS dcode FROM public.my_invite() \gset
SELECT pg_temp.ok('10a an 8-letter invite code, the same every time', :'dcode' ~ '^[a-z0-9]{8}$' AND (SELECT code FROM public.my_invite()) = :'dcode');
RESET ROLE; SET ROLE service_role;
SELECT pg_temp.ok('10b the invite page knows who invites (service role)', (SELECT full_name FROM public.invite_preview(upper(:'dcode'))) = 'Dora');
RESET ROLE; SET ROLE anon;
SELECT pg_temp.ok('10c ... anon can''t ask directly', pg_temp.fails(format('SELECT * FROM public.invite_preview(%L)', :'dcode')));
RESET ROLE; SELECT pg_temp.as_user(:F); SET ROLE authenticated;
SELECT pg_temp.ok('10d a new account claims it: friends at once', (SELECT status FROM public.claim_invite(:'dcode')) = 'ok');
RESET ROLE;
SELECT pg_temp.ok('10e mutual follow, invited_by, the inviter is told',
  private.are_friends(:D, :F) AND (SELECT invited_by FROM public.profiles WHERE id = :F) = :D
  AND EXISTS (SELECT 1 FROM public.notifications WHERE user_id = :D AND actor_id = :F AND kind = 'invite_joined'));
SELECT pg_temp.as_user(:F); SET ROLE authenticated;
SELECT pg_temp.ok('10f only once; not your own; not for old accounts', (SELECT status FROM public.claim_invite(:'dcode')) = 'already'
  AND (SELECT joined FROM public.my_invite()) = 0);
RESET ROLE; SELECT pg_temp.as_user(:D); SET ROLE authenticated;
SELECT pg_temp.ok('10g ... (self)', (SELECT status FROM public.claim_invite(:'dcode')) = 'self' AND (SELECT joined FROM public.my_invite()) = 1);
RESET ROLE;
UPDATE public.profiles SET created_at = now() - interval '30 days' WHERE id = :C;
SELECT pg_temp.as_user(:C); SET ROLE authenticated;
SELECT pg_temp.ok('10h ... (old account)', (SELECT status FROM public.claim_invite(:'dcode')) = 'too_old'
  AND (SELECT status FROM public.claim_invite('zzzzzzzz')) = 'not_found');
SELECT pg_temp.ok('10i nobody can set invited_by / invite_code by hand', pg_temp.fails(format('UPDATE public.profiles SET invited_by = %L WHERE id = auth.uid()', :D)));
RESET ROLE;

-- 11 leaderboard, unlock
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('11a leaderboard: every NTUA school, most students first',
  (SELECT count(*) FROM public.campus_leaderboard()) = 9
  AND (SELECT department_id FROM public.campus_leaderboard() LIMIT 1) = 'ntua-civil'
  AND (SELECT students FROM public.campus_leaderboard() WHERE department_id = 'ntua-civil') = 2);
SELECT pg_temp.ok('11b campus open by default', (SELECT is_open AND min_students = 0 FROM public.campus_status()));
RESET ROLE; SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT pg_temp.ok('11c every campus open, even for an admin there is no threshold to set',
  NOT EXISTS (SELECT 1 FROM public.admin_campuses() WHERE NOT is_open)
  AND pg_temp.fails($$SELECT public.admin_set_campus('ntua', 50)$$));
RESET ROLE; SELECT pg_temp.as_user(:B); SET ROLE authenticated;
RESET ROLE; SELECT pg_temp.as_user(:C); SET ROLE authenticated;
SELECT pg_temp.ok('11d non-students: no status, no leaderboard', NOT EXISTS (SELECT 1 FROM public.campus_status()) AND NOT EXISTS (SELECT 1 FROM public.campus_leaderboard()));
RESET ROLE;

-- 12 campus moderators
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT public.admin_set_campus_moderator('@' || (SELECT username FROM public.profiles WHERE id = :B), 'ntua', true);
SELECT pg_temp.ok('12a admin names a campus moderator (a student of it only)',
  (SELECT count(*) FROM public.admin_campus_moderators('ntua')) = 1
  AND pg_temp.fails(format($$SELECT public.admin_set_campus_moderator(%L, 'ntua', true)$$, (SELECT username FROM public.profiles WHERE id = :C))));
RESET ROLE; SELECT pg_temp.as_user(:D); SET ROLE authenticated;
DELETE FROM public.notifications;
SELECT public.report_content('post', :'cv', 'harassment');
RESET ROLE;
INSERT INTO storage.objects (bucket_id, name) VALUES ('voices', '00000000-0000-0000-0000-00000000000c/pub.m4a');
SELECT pg_temp.as_user(:C); SET ROLE authenticated;
SELECT public.create_post(p_path := '00000000-0000-0000-0000-00000000000c/pub.m4a', p_mime := 'audio/mp4', p_duration_ms := 2000) AS pub \gset
RESET ROLE; SELECT pg_temp.as_user(:D); SET ROLE authenticated;
SELECT public.report_content('post', :'pub', 'spam');
RESET ROLE;
SELECT pg_temp.ok('12b the moderator gets the report notice for the campus voice',
  EXISTS (SELECT 1 FROM public.notifications WHERE user_id = :B AND kind = 'report'));
SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('12c moderator: my_staff_role, sees only campus reports, without the reporter',
  (SELECT NOT is_admin AND moderates = 'ntua' FROM public.my_staff_role())
  AND (SELECT count(*) FROM public.admin_reports()) = 1 AND (SELECT reporter_username IS NULL AND target_id = :'cv' FROM public.admin_reports())
  AND public.admin_open_reports() = 1);
SELECT pg_temp.ok('12d moderator: hide or dismiss only; nothing outside the campus',
  pg_temp.fails(format($$SELECT public.admin_resolve_report(%L, 'disable_user')$$, (SELECT id FROM public.admin_reports() LIMIT 1)))
  AND pg_temp.fails(format('SELECT public.admin_set_post_hidden(%L, true)', :'pub')));
SELECT public.admin_resolve_report((SELECT id FROM public.admin_reports() LIMIT 1), 'hide_post');
RESET ROLE;
SELECT pg_temp.ok('12e ... hides the campus voice', (SELECT hidden FROM public.posts WHERE id = :'cv'));
SELECT pg_temp.as_user(:A); SET ROLE authenticated;
SELECT pg_temp.ok('12f admins still see everything (with the reporter)', (SELECT count(*) FROM public.admin_reports()) >= 1
  AND (SELECT reporter_username IS NOT NULL FROM public.admin_reports() WHERE target_id = :'pub'));
SELECT public.admin_set_campus_moderator((SELECT username FROM public.profiles WHERE id = :B), 'ntua', false);
RESET ROLE; SELECT pg_temp.as_user(:B); SET ROLE authenticated;
SELECT pg_temp.ok('12g removed moderator: no access', pg_temp.fails('SELECT * FROM public.admin_reports()'));
RESET ROLE;

-- 13 Attica universities
SELECT pg_temp.ok('13a 1740 open institutions; every Greek / Cypriot public one has departments',
  (SELECT count(*) FROM public.universities WHERE open) = 1740
  AND NOT EXISTS (SELECT 1 FROM public.universities u WHERE u.position < 100 AND u.id NOT IN ('ouc','unic','euc','frederick','nup','uclancy',
    'city','mitropolitiko','bca','ist','nyc','medcollege','act','hau','perrotis')
    AND NOT EXISTS (SELECT 1 FROM public.departments d WHERE d.university_id = u.id)));
SELECT pg_temp.ok('13b each address to its university',
  private.university_for_email('sdi2000001@di.uoa.gr') = 'uoa' AND private.university_for_email('p3200001@aueb.gr') = 'aueb'
  AND private.university_for_email('mpsp1@unipi.gr') = 'unipi' AND private.university_for_email('a@panteion.gr') = 'panteion'
  AND private.university_for_email('ice19001@uniwa.gr') = 'uniwa' AND private.university_for_email('st1@aua.gr') = 'aua'
  AND private.university_for_email('it2@hua.gr') = 'hua' AND private.university_for_email('a@asfa.gr') = 'asfa'
  AND private.university_for_email('a@aspete.gr') = 'aspete' AND private.university_for_email('a@uoa.gr.evil.com') IS NULL
  AND private.university_for_email('a@fakeuoa.gr') IS NULL);
SELECT pg_temp.ok('13c short labels are unique inside each university',
  NOT EXISTS (SELECT 1 FROM public.departments GROUP BY university_id, short_el HAVING count(*) > 1));
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-00000000000e', 'med@x', '{"full_name":"Eleni"}');
\set E '''00000000-0000-0000-0000-00000000000e'''
SET ROLE service_role;
SELECT public.student_code_issue(:E, 'med1@med.uoa.gr', '246810') AS uni_e \gset
RESET ROLE;
SELECT pg_temp.ok('13d a code for an ΕΚΠΑ address', :'uni_e' = 'uoa');
SELECT pg_temp.as_user(:E); SET ROLE authenticated;
SELECT public.verify_student_code('246810') AS verified_e \gset
SELECT pg_temp.ok('13e verified at ΕΚΠΑ', :'verified_e' = 'ok'
  AND (SELECT university_id = 'uoa' FROM public.profiles WHERE id = auth.uid()));
SELECT public.set_student_info('uoa-med', 6);
SELECT pg_temp.ok('13f Medicine has a 6th year; master''s is 8, PhD 9; law has no 6th',
  (SELECT study_year = 6 FROM public.profiles WHERE id = auth.uid())
  AND pg_temp.fails($$SELECT public.set_student_info('uoa-law', 6)$$)
  AND pg_temp.fails($$SELECT public.set_student_info('ntua-ece', 1)$$)
  AND pg_temp.err($$SELECT public.set_student_info('uoa-law', 8)$$) = 'none'
  AND pg_temp.err($$SELECT public.set_student_info('uoa-law', 9)$$) = 'none');
SELECT public.set_student_info('uoa-med', 6);
RESET ROLE;
SELECT pg_temp.ok('13g ΕΚΠΑ school-year group, labelled for everyone',
  (SELECT name = 'Ιατρική · 6ο έτος' AND description = '6ο έτος · Ιατρικής · Εθνικό και Καποδιστριακό Πανεπιστήμιο Αθηνών.' AND university_id = 'uoa'
   FROM public.groups WHERE auto AND department_id = 'uoa-med' AND study_year = 6)
  AND EXISTS (SELECT 1 FROM public.group_members m JOIN public.groups g ON g.id = m.group_id
              WHERE g.auto AND g.department_id = 'uoa-med' AND g.study_year IS NULL AND m.user_id = :E));
SELECT pg_temp.ok('13h year labels', private.year_label(6) = '6ο έτος' AND private.year_label(8) = 'Μεταπτυχιακό'
  AND private.year_label(9) = 'Διδακτορικό' AND private.year_label(7) IS NULL);
SELECT pg_temp.ok('13i profiles refuse year 7', pg_temp.fails(format('UPDATE public.profiles SET study_year = 7 WHERE id = %L', :E)));
SELECT pg_temp.as_user(:E); SET ROLE authenticated;
SELECT pg_temp.ok('13j admin overview: admins only', pg_temp.fails('SELECT * FROM public.admin_campuses()'));
RESET ROLE;
INSERT INTO private.admins (user_id) VALUES (:E);
SELECT pg_temp.as_user(:E); SET ROLE authenticated;
SELECT pg_temp.ok('13k admin overview lists every open campus with its students',
  (SELECT count(*) FROM public.admin_campuses()) = 1740
  AND (SELECT students FROM public.admin_campuses() WHERE university_id = 'uoa') = 1);
RESET ROLE;
SELECT pg_temp.ok('13l campus news feeds for 7 more universities, into Ανακοινώσεις',
  (SELECT count(DISTINCT university_id) FROM private.news_feeds WHERE university_id IN ('uoa','aueb','panteion','uniwa','hua','asfa','aspete') AND section_id = 'announcements' AND enabled) = 7);
SELECT pg_temp.ok('13m ACG / Deree: @acg.edu, 35 majors, 4 years, its news feed',
  private.university_for_email('jdoe@acg.edu') = 'acg' AND private.university_for_email('a@acg.edu.gr') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'acg') = 35
  AND NOT EXISTS (SELECT 1 FROM public.departments WHERE university_id = 'acg' AND years <> 4)
  AND EXISTS (SELECT 1 FROM private.news_feeds WHERE university_id = 'acg' AND section_id = 'announcements'));
SELECT pg_temp.ok('13n Greece + Cyprus: sub-domains and second domains resolve, look-alikes do not',
  private.university_for_email('a@ece.auth.gr') = 'auth' AND private.university_for_email('up1@upnet.gr') = 'upatras'
  AND private.university_for_email('a@edu.hmu.gr') = 'hmu' AND private.university_for_email('a@stud.frederick.ac.cy') = 'frederick'
  AND private.university_for_email('a@ucy.ac.cy') = 'ucy' AND private.university_for_email('a@uom.edu.gr') = 'uom'
  AND private.university_for_email('a@ihu.edu.gr') = 'ihu' AND private.university_for_email('a@citycollege.eu') = 'city'
  AND private.university_for_email('a@notauth.gr') IS NULL AND private.university_for_email('a@auth.gr.example.com') IS NULL
  AND (SELECT years FROM public.departments WHERE id = 'auth-med') = 6);
SELECT pg_temp.ok('13o USC: @usc.edu (also sub-domains), 22 schools, 4 years, USC Today feed',
  private.university_for_email('ttrojan@usc.edu') = 'usc' AND private.university_for_email('a@marshall.usc.edu') = 'usc'
  AND private.university_for_email('a@usc.edu.evil.com') IS NULL AND private.university_for_email('a@nousc.edu') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'usc') = 22
  AND NOT EXISTS (SELECT 1 FROM public.departments WHERE university_id = 'usc' AND years <> 4)
  AND EXISTS (SELECT 1 FROM private.news_feeds WHERE university_id = 'usc' AND section_id = 'announcements' AND enabled));
SELECT pg_temp.ok('13o2 Temple: @temple.edu (also sub-domains), 16 schools, 4 years, Temple Now feed',
  private.university_for_email('tuh12345@temple.edu') = 'temple' AND private.university_for_email('a@fox.temple.edu') = 'temple'
  AND private.university_for_email('a@temple.edu.evil.com') IS NULL AND private.university_for_email('a@notemple.edu') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'temple') = 16
  AND NOT EXISTS (SELECT 1 FROM public.departments WHERE university_id = 'temple' AND years <> 4)
  AND (SELECT short_el = name_el FROM public.universities WHERE id = 'temple')
  AND EXISTS (SELECT 1 FROM private.news_feeds WHERE university_id = 'temple' AND section_id = 'announcements' AND enabled));
SELECT pg_temp.ok('13p Daily Trojan → USC Φοιτητική ζωή; its Classifieds are left out',
  (SELECT private.route_headline(id, 'https://dailytrojan.com/2026/10/02/usg-allocates/', 'USG allocates $2,041 for Period Pantry') = 'campuslife'
     AND private.route_headline(id, 'https://dailytrojan.com/2026/10/02/classifieds-october-2-2026/', 'Classifieds – October 2, 2026') IS NULL
   FROM private.news_feeds WHERE url = 'https://dailytrojan.com/feed/' AND university_id = 'usc'));
SELECT pg_temp.ok('13o3 Villanova: @villanova.edu, 6 colleges, The Villanovan',
  private.university_for_email('jdoe1@villanova.edu') = 'villanova' AND private.university_for_email('a@notvillanova.edu') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'villanova') = 6
  AND EXISTS (SELECT 1 FROM private.news_feeds WHERE university_id = 'villanova' AND section_id = 'campuslife' AND enabled));
SELECT pg_temp.ok('13o4 Northeastern: @northeastern.edu and the older @husky.neu.edu, 10 colleges, 2 feeds',
  private.university_for_email('doe.j@northeastern.edu') = 'northeastern' AND private.university_for_email('doe.j@husky.neu.edu') = 'northeastern'
  AND private.university_for_email('a@neu.edu.tr') IS DISTINCT FROM 'northeastern' AND private.university_for_email('a@notneu.edu') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'northeastern') = 10
  AND (SELECT count(*) FROM private.news_feeds WHERE university_id = 'northeastern' AND enabled) = 2);
SELECT pg_temp.ok('13q LSE: @lse.ac.uk, 25 departments, 3 years (+ master''s / PhD), The Beaver feed',
  private.university_for_email('j.doe@lse.ac.uk') = 'lse' AND private.university_for_email('a@lse.ac.uk.evil.com') IS NULL
  AND (SELECT count(*) FROM public.departments WHERE university_id = 'lse') = 25
  AND NOT EXISTS (SELECT 1 FROM public.departments WHERE university_id = 'lse' AND years <> 3)
  AND EXISTS (SELECT 1 FROM private.news_feeds WHERE university_id = 'lse' AND url LIKE 'https://thebeaverlse.co.uk/%' AND enabled));
SELECT pg_temp.ok('13r Europe E1: 157 institutions, E2 ones without departments; student domains and sub-domains resolve',
  (SELECT count(*) FROM public.universities WHERE position BETWEEN 100 AND 999) = 157
  AND NOT EXISTS (SELECT 1 FROM public.departments d JOIN public.universities u ON u.id = d.university_id WHERE u.position >= 1000)
  AND private.university_for_email('ge12abc@mytum.de') = 'tum' AND private.university_for_email('a.b@student.uva.nl') = 'uva'
  AND private.university_for_email('mario.rossi@studbocconi.it') = 'bocconi' AND private.university_for_email('a@ucdconnect.ie') = 'ucd'
  AND private.university_for_email('a.b@chch.ox.ac.uk') = 'oxford' AND private.university_for_email('a@studenti.unipi.it') = 'unipisa'
  AND private.university_for_email('a@unipi.gr') = 'unipi' AND private.university_for_email('a@ethz.ch.evil.com') IS NULL);
SELECT pg_temp.ok('13s Europe E2: 1535 more from the domain list; old domains join the curated row, curated rows win',
  (SELECT count(*) FROM public.universities WHERE position >= 1000) = 1535
  AND private.university_for_email('a@unirsm.sm') = 'unirsm' AND private.university_for_email('a@stud.puv.fi') = 'puv'
  AND private.university_for_email('a@hut.fi') = 'aalto' AND private.university_for_email('a@sgul.ac.uk') = 'cityuol'
  AND private.university_for_email('a@tum.de') = 'tum'
  AND (SELECT count(*) FROM public.universities WHERE id = 'aalto' AND 'hut.fi' = ANY (email_domains)) = 1);
SELECT pg_temp.ok('13t UK + Ireland departments: 691, every one of the 26 has 10+, years by degree',
  (SELECT count(*) FROM public.departments d WHERE d.university_id IN ('oxford','cambridge','imperial','ucl','kcl','edinburgh',
    'manchester','bristol','warwick','glasgow','durham','standrews','southampton','leeds','birmingham','sheffield','nottingham',
    'qmul','bath','exeter','york','lancaster','cityuol','strathclyde','tcd','ucd')) = 691
  AND (SELECT count(*) FROM (SELECT university_id FROM public.departments WHERE university_id IN ('oxford','cambridge','imperial',
    'ucl','kcl','edinburgh','manchester','bristol','warwick','glasgow','durham','standrews','southampton','leeds','birmingham',
    'sheffield','nottingham','qmul','bath','exeter','york','lancaster','cityuol','strathclyde','tcd','ucd')
    GROUP BY university_id HAVING count(*) >= 10) x) = 26
  AND (SELECT years FROM public.departments WHERE id = 'oxford-medicine') = 6
  AND (SELECT years FROM public.departments WHERE id = 'edinburgh-informatics') = 5
  AND (SELECT years FROM public.departments WHERE id = 'kcl-law') = 3);
SELECT pg_temp.ok('13u CH / DE / AT / NL / BE / LU departments: 557 over 51 universities, years by degree',
  (SELECT count(*) FROM public.departments d JOIN public.universities u ON u.id = d.university_id
     WHERE u.id IN ('ethz','epfl','uzh','unige','unibe','unil','unibas','unisg','tum','lmu','heidelberg','fuberlin','huberlin',
       'tuberlin','rwth','kit','freiburg','tuebingen','bonn','hamburg','goettingen','tudresden','goethe','koeln','mannheim',
       'tudarmstadt','stuttgart','charite','tudelft','uva','leiden','utrecht','eur','rug','wur','tue','vuamsterdam','maastricht',
       'utwente','tilburg','radboud','kuleuven','ugent','uclouvain','ulb','vub','uantwerpen','unilu','univie','tuwien','wu')) = 557
  AND (SELECT count(DISTINCT university_id) FROM public.departments WHERE university_id IN ('ethz','charite','wu','unilu','kuleuven')) = 5
  AND (SELECT years FROM public.departments WHERE id = 'lmu-law') = 5
  AND (SELECT years FROM public.departments WHERE id = 'univie-law') = 4
  AND (SELECT years FROM public.departments WHERE id = 'ugent-vet') = 6
  AND (SELECT years FROM public.departments WHERE id = 'tum-informatics') = 3);
SELECT pg_temp.ok('13v FR / IT / ES / PT / MT departments: 605 over 46 universities, years by country',
  (SELECT count(*) FROM public.departments WHERE university_id IN ('psl','polytechnique','sorbonne','parissaclay','sciencespo','hec',
    'paris1','upcite','centralesupelec','essec','insead','uga','unistra','enssaclay','enslyon','aixmarseille','polimi','bocconi',
    'sapienza','unibo','unipd','unimi','polito','sns','unipisa','unifi','unina','unito','luiss','ub','uab','ucm','uam','upf','upm',
    'upc','uc3m','uv','unav','ieu','esade','ulisboa','uporto','ucoimbra','unl','um')) = 605
  AND (SELECT years FROM public.departments WHERE id = 'bocconi-law') = 5
  AND (SELECT years FROM public.departments WHERE id = 'ucm-law') = 4
  AND (SELECT years FROM public.departments WHERE id = 'ulisboa-law') = 4
  AND (SELECT years FROM public.departments WHERE id = 'sorbonne-medicine') = 6
  AND (SELECT years FROM public.departments WHERE id = 'enslyon-maths') = 4);
SELECT pg_temp.ok('13w Nordic / central-eastern departments: 504; every E1 university now has departments',
  (SELECT count(*) FROM public.departments WHERE university_id IN ('ucph','dtu','aarhus','cbs','karolinska','kth','lund','uppsala',
    'stockholm','chalmers','gu','hhs','helsinki','aalto','uio','ntnu','uib','bi','hi','uw','uj','pw','cuni','cvut','elte','bme',
    'unibuc','unisofia','bgacrs','unizg','unilj','tartu','vilnius','rtu')) = 504
  AND NOT EXISTS (SELECT 1 FROM public.universities u WHERE u.position BETWEEN 100 AND 999
    AND NOT EXISTS (SELECT 1 FROM public.departments d WHERE d.university_id = u.id))
  AND (SELECT years FROM public.departments WHERE id = 'kth-cs') = 5
  AND (SELECT years FROM public.departments WHERE id = 'uio-psychology') = 6
  AND (SELECT years FROM public.departments WHERE id = 'uw-law') = 5
  AND (SELECT years FROM public.departments WHERE id = 'unisofia-physics') = 4);
SELECT pg_temp.ok('13x UK / Irish campus feeds: 22 over 18 universities, student papers → campus life',
  (SELECT count(*) FROM private.news_feeds WHERE university_id IN ('oxford','cambridge','imperial','kcl','manchester','bristol',
    'warwick','glasgow','standrews','southampton','leeds','birmingham','nottingham','exeter','york','strathclyde','tcd','ucd')) = 22
  AND (SELECT section_id FROM private.news_feeds WHERE url = 'https://cherwell.org/feed/') = 'campuslife'
  AND (SELECT section_id FROM private.news_feeds WHERE url = 'https://www.cam.ac.uk/news/feed') = 'announcements');
SELECT pg_temp.ok('13y CH / DE / AT / NL / BE campus feeds: 20 over 19 universities',
  (SELECT count(*) FROM private.news_feeds WHERE university_id IN ('ethz','epfl','unige','fuberlin','bonn','charite','heidelberg',
    'wu','tudelft','uva','utrecht','rug','wur','vuamsterdam','utwente','radboud','ugent','ulb','vub')) = 20
  AND (SELECT count(DISTINCT university_id) FROM private.news_feeds WHERE url LIKE 'https://%ugent.be/%') = 1);
SELECT pg_temp.ok('13z FR / IT / ES / PT campus feeds: 16, one per university, announcements',
  (SELECT count(*) FROM private.news_feeds WHERE university_id IN ('sciencespo','psl','sorbonne','parissaclay','upcite',
    'centralesupelec','uga','sapienza','polito','sns','unimi','unipisa','unipd','upc','ulisboa','uporto')
    AND section_id = 'announcements') = 16);
SELECT pg_temp.ok('13za Nordic / central-eastern campus feeds: 13 over 12 universities',
  (SELECT count(*) FROM private.news_feeds WHERE university_id IN ('ucph','lund','helsinki','aalto','hi','uw','pw','bme','unibuc',
    'bgacrs','unilj','tartu')) = 13);
SELECT pg_temp.ok('13zb no abbreviations: every university short name is its full name; auto groups are named by department',
  NOT EXISTS (SELECT 1 FROM public.universities WHERE short_el <> name_el OR short_en <> name_en)
  AND (SELECT short_el FROM public.universities WHERE id = 'ntua') = (SELECT name_el FROM public.universities WHERE id = 'ntua')
  AND private.auto_group_name('acg-it', NULL) = (SELECT name_el FROM public.departments WHERE id = 'acg-it')
  AND private.auto_group_name('ntua-ece', 3) = 'ΗΜΜΥ · 3ο έτος'
  AND private.auto_group_description('ntua-ece', 3) LIKE '%Εθνικό Μετσόβιο Πολυτεχνείο.');

-- 14 3-step sign-up: a session opened with a code mailed to an academic address verifies the student at once
INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'el20001@mail.ntua.gr'),
  ('00000000-0000-0000-0000-0000000000c2', 'someone@gmail.com'),
  ('00000000-0000-0000-0000-0000000000c3', 'EL20001@mail.ntua.gr');
CREATE FUNCTION pg_temp.as_otp(u text, method text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', u, false);
  PERFORM set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated',
    'amr', json_build_array(json_build_object('method', method, 'timestamp', 1)))::text, false); END $$;
GRANT EXECUTE ON FUNCTION pg_temp.as_otp(text, text) TO authenticated;
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c1', 'password');
SELECT pg_temp.ok('14a a password session proves nothing', public.claim_student_email() = 'not_otp'
  AND (SELECT university_id FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000c1') IS NULL);
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c1', 'otp');
SELECT public.claim_student_email() AS claim \gset
-- (checked in its own statement: a subquery in the same one would see the profile before the function's update)
SELECT pg_temp.ok('14b a code session on @mail.ntua.gr → verified ΕΜΠ student', :'claim' = 'ok'
  AND (SELECT university_id = 'ntua' AND student_verified_at IS NOT NULL FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000c1'));
SELECT pg_temp.ok('14c asking again is harmless', public.claim_student_email() = 'ok');
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c2', 'otp');
SELECT pg_temp.ok('14d a non-academic address is refused', public.claim_student_email() = 'not_academic');
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c3', 'magiclink');
-- (since 2026-11-23 the empty second account is dropped and the first keeps the address: still one account)
SELECT pg_temp.ok('14e the same address (any case) can verify one account only', public.claim_student_email() = 'moved');
SELECT pg_temp.ok('14f anon cannot call it', NOT has_function_privilege('anon', 'public.claim_student_email()', 'execute'));
RESET ROLE;
-- a stranger made a password account for this address before its owner ever signed in
INSERT INTO auth.users (id, email, encrypted_password) VALUES ('00000000-0000-0000-0000-0000000000c4', 'el20004@mail.ntua.gr', 'strangers-hash');
INSERT INTO auth.sessions (id, user_id) VALUES
  ('00000000-0000-0000-0000-0000000005e1', '00000000-0000-0000-0000-0000000000c4'),
  ('00000000-0000-0000-0000-0000000005e2', '00000000-0000-0000-0000-0000000000c4');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c4', false);
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000c4","role":"authenticated","session_id":"00000000-0000-0000-0000-0000000005e1","amr":[{"method":"otp","timestamp":1}]}', false);
SET ROLE authenticated;
SELECT public.claim_student_email() AS claim \gset
RESET ROLE;
SELECT pg_temp.ok('14h the first code sign-in removes an earlier password and every other session', :'claim' = 'ok'
  AND (SELECT encrypted_password IS NULL FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000c4')
  AND (SELECT array_agg(id::text) FROM auth.sessions WHERE user_id = '00000000-0000-0000-0000-0000000000c4') = ARRAY['00000000-0000-0000-0000-0000000005e1']);
SELECT pg_temp.as_user('00000000-0000-0000-0000-0000000000c1');
SET ROLE authenticated;
SELECT pg_temp.ok('14i nobody reads another profile''s invite code or who invited them',
  pg_temp.fails('SELECT invite_code FROM public.profiles') AND pg_temp.fails('SELECT invited_by FROM public.profiles')
  AND pg_temp.fails('SELECT * FROM public.profiles')
  AND (SELECT count(*) FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000c4') = 1);
RESET ROLE;
-- audit part 2: whatever the stranger planted in the pre-registered account goes at the first code sign-in
INSERT INTO auth.users (id, email, encrypted_password) VALUES ('00000000-0000-0000-0000-0000000000c5', 'el20005@mail.ntua.gr', 'strangers-hash');
SELECT pg_temp.ok('14j a code sign-up is not named after its address (often the registry number)',
  (SELECT username ~ '^user[0-9a-f]{8}$' FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000c5'));
INSERT INTO public.follows (follower_id, followee_id) VALUES
  ('00000000-0000-0000-0000-0000000000c5', '00000000-0000-0000-0000-0000000000c1'),
  ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000c5');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c5', 'otp');
SELECT public.claim_student_email() AS claim \gset
UPDATE public.profiles SET full_name = 'Νίκη Δοκιμή' WHERE id = '00000000-0000-0000-0000-0000000000c5';
RESET ROLE;
SELECT pg_temp.ok('14k follows planted before the owner proved the mailbox are gone', :'claim' = 'ok'
  AND NOT EXISTS (SELECT 1 FROM public.follows WHERE '00000000-0000-0000-0000-0000000000c5' IN (follower_id, followee_id)));
SELECT pg_temp.ok('14l the first real name gives a readable username',
  (SELECT username = 'niki.dokimi' FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000c5'));
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000c6', 'el20005+second@mail.ntua.gr');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c6', 'otp');
SELECT pg_temp.ok('14m a +tag is the same mailbox: one account (the new empty one is dropped)', public.claim_student_email() = 'moved');
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated","session_id":"00000000-0000-0000-0000-0000000005e9"}', false);
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c1', false);
SELECT pg_temp.ok('14n a token of a session that no longer exists is refused', pg_temp.fails('SELECT * FROM public.my_invite()'));
RESET ROLE;
UPDATE public.profiles SET disabled = true WHERE id = '00000000-0000-0000-0000-0000000000c5';
DELETE FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000c5';
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000c7', 'el20005@mail.ntua.gr');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000c7', 'otp');
SELECT pg_temp.ok('14o a banned student who deletes the account cannot verify the same address again', public.claim_student_email() = 'email_taken');
RESET ROLE;
-- 2026-11-23: an older account (personal email + password) verified with an academic address; a code sign-in to that
-- address made a second, empty account → the older one takes the address, the empty one goes
INSERT INTO auth.users (id, email, encrypted_password) VALUES ('00000000-0000-0000-0000-0000000000d1', 'old.self@gmail.com', 'hash');
INSERT INTO private.student_emails (email_hash, user_id, university_id)
VALUES (private.sha(private.email_key('smd2200078@mail.ntua.gr')), '00000000-0000-0000-0000-0000000000d1', 'ntua');
UPDATE public.profiles SET university_id = 'ntua', student_verified_at = now() WHERE id = '00000000-0000-0000-0000-0000000000d1';
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d2', 'smd2200078@mail.ntua.gr');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000d2', 'otp');
SELECT public.claim_student_email() AS claim \gset
RESET ROLE;
SELECT pg_temp.ok('14p a code sign-in to an address that verifies an older account moves the address there',
  :'claim' = 'moved'
  AND NOT EXISTS (SELECT 1 FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d2')
  AND (SELECT email FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d1') = 'smd2200078@mail.ntua.gr'
  AND (SELECT student_verified_at IS NOT NULL FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000d1'));
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000d1', 'otp');
SELECT pg_temp.ok('14q the next code opens the older account, verified as before', public.claim_student_email() = 'ok');
RESET ROLE;
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d4', 'other.self@gmail.com'),
  ('00000000-0000-0000-0000-0000000000d3', 'el20006@mail.ntua.gr');
INSERT INTO private.student_emails (email_hash, user_id, university_id)
VALUES (private.sha(private.email_key('el20006@mail.ntua.gr')), '00000000-0000-0000-0000-0000000000d4', 'ntua');
INSERT INTO public.posts (author_id, title) VALUES ('00000000-0000-0000-0000-0000000000d3', 'already used');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000d3', 'otp');
SELECT public.claim_student_email() AS claim \gset
RESET ROLE;
SELECT pg_temp.ok('14r an account with its own content is never dropped: «already used»', :'claim' = 'email_taken'
  AND EXISTS (SELECT 1 FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d3'));
-- the student screen (/student) finds the older account too
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d7', 'older.self@gmail.com');
INSERT INTO private.student_emails (email_hash, user_id, university_id)
VALUES (private.sha(private.email_key('smd2200079@mail.ntua.gr')), '00000000-0000-0000-0000-0000000000d7', 'ntua');
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d6', 'new.self@gmail.com');
SET ROLE service_role;
SELECT public.student_code_issue('00000000-0000-0000-0000-0000000000d6', 'smd2200079@mail.ntua.gr', '135790');
SELECT public.student_code_issue('00000000-0000-0000-0000-0000000000d3', 'smd2200079@mail.ntua.gr', '135791');
SET ROLE authenticated;
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000d6', 'password');
SELECT public.verify_student_code('135790', 'SMD2200079@mail.ntua.gr') AS v \gset
SELECT pg_temp.as_otp('00000000-0000-0000-0000-0000000000d3', 'otp');
SELECT public.verify_student_code('135791', 'smd2200079@mail.ntua.gr') AS v2 \gset
RESET ROLE;
SELECT pg_temp.ok('14s a correct code on the student screen moves an empty account to the older one',
  :'v' = 'moved'
  AND NOT EXISTS (SELECT 1 FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d6')
  AND (SELECT email FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d7') = 'smd2200079@mail.ntua.gr');
SELECT pg_temp.ok('14t … but never an account with its own content', :'v2' = 'email_taken'
  AND EXISTS (SELECT 1 FROM auth.users WHERE id = '00000000-0000-0000-0000-0000000000d3')
  AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = '00000000-0000-0000-0000-0000000000d3' AND student_verified_at IS NOT NULL));
SET ROLE anon;
SELECT pg_temp.ok('14g signed-out visitors can read universities and departments (the sign-up names the university)',
  (SELECT count(*) FROM public.universities WHERE id = 'ntua') = 1 AND (SELECT count(*) FROM public.departments WHERE university_id = 'ntua') = 9);
RESET ROLE;
