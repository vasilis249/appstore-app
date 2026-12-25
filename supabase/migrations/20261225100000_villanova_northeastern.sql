-- Villanova University and Northeastern University (USA), user request 2026-12-25. Student addresses: @villanova.edu;
-- @northeastern.edu, and the older @husky.neu.edu, still delivered (its.northeastern.edu) → neu.edu with its
-- sub-domains. MX of all checked 2026-12-25. Departments = the colleges / schools on each university's own site,
-- English names, short names of the universities = full names. Years: 4; Northeastern's colleges 5 (co-op plans),
-- Bouvé 6 (PharmD). Campus news: The Villanovan and The Huntington News (student papers), Northeastern Global News.
-- Villanova has no RSS of its own.
INSERT INTO public.universities (id, name_el, name_en, short_el, short_en, email_domains, city, open, position, min_students) VALUES
  ('villanova', 'Villanova University', 'Villanova University', 'Villanova University', 'Villanova University',
   ARRAY['villanova.edu'], 'Βιλανόβα, Πενσιλβάνια, ΗΠΑ', true, 63, 0),
  ('northeastern', 'Northeastern University', 'Northeastern University', 'Northeastern University', 'Northeastern University',
   ARRAY['northeastern.edu', 'neu.edu'], 'Βοστώνη, ΗΠΑ', true, 64, 0)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.departments (id, university_id, name_el, name_en, short_el, short_en, years, position)
SELECT uni || '-' || slug, uni, name, name, short, short, years, pos
FROM (VALUES
  ('villanova', 'clas', 'College of Liberal Arts & Sciences', 'Liberal Arts & Sciences', 4, 1),
  ('villanova', 'business', 'Villanova School of Business', 'Business', 4, 2),
  ('villanova', 'engineering', 'College of Engineering', 'Engineering', 4, 3),
  ('villanova', 'nursing', 'M. Louise Fitzpatrick College of Nursing', 'Nursing', 4, 4),
  ('villanova', 'law', 'Charles Widger School of Law', 'Law', 4, 5),
  ('villanova', 'cps', 'College of Professional Studies', 'Professional Studies', 4, 6),
  ('northeastern', 'khoury', 'Khoury College of Computer Sciences', 'Khoury Computer Sciences', 5, 1),
  ('northeastern', 'engineering', 'College of Engineering', 'Engineering', 5, 2),
  ('northeastern', 'business', 'D''Amore-McKim School of Business', 'D''Amore-McKim Business', 5, 3),
  ('northeastern', 'bouve', 'Bouvé College of Health Sciences', 'Bouvé Health Sciences', 6, 4),
  ('northeastern', 'science', 'College of Science', 'Science', 5, 5),
  ('northeastern', 'cssh', 'College of Social Sciences and Humanities', 'Social Sciences and Humanities', 5, 6),
  ('northeastern', 'camd', 'College of Arts, Media and Design', 'Arts, Media and Design', 5, 7),
  ('northeastern', 'mills', 'Mills College at Northeastern', 'Mills College', 5, 8),
  ('northeastern', 'cps', 'College of Professional Studies', 'Professional Studies', 5, 9),
  ('northeastern', 'law', 'School of Law', 'Law', 4, 10)
) AS d(uni, slug, name, short, years, pos)
ON CONFLICT (id) DO NOTHING;

INSERT INTO private.news_feeds (section_id, name, url, university_id) VALUES
  ('campuslife', 'The Villanovan', 'https://villanovan.com/feed/', 'villanova'),
  ('campuslife', 'The Huntington News', 'https://huntnewsnu.com/feed/', 'northeastern'),
  ('announcements', 'Northeastern Global News', 'https://news.northeastern.edu/feed/', 'northeastern')
ON CONFLICT (url) DO NOTHING;
