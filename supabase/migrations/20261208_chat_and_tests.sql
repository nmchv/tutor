-- NMCHV Tutor: переписка и психологические тесты.
-- Выполнить один раз в Supabase → SQL Editor (повторный запуск безопасен).
-- Рассчитано на вашу базу: роли super_admin / teacher / student, tutor_students.status.
-- Чужие политики доступа не удаляются.
BEGIN;

-- ───── роли (SECURITY DEFINER, чтобы не зацикливать RLS) ─────
-- Возвращает 'admin' | 'tutor' | 'student' по tutor_user_roles, user_roles и super_admin_accounts.
CREATE OR REPLACE FUNCTION public.tutor_role_of(p_user uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH r AS (
    SELECT role FROM public.tutor_user_roles WHERE user_id = p_user
    UNION ALL SELECT role FROM public.user_roles WHERE user_id = p_user
    UNION ALL SELECT 'super_admin' FROM public.super_admin_accounts WHERE user_id = p_user
  )
  SELECT CASE WHEN EXISTS (SELECT 1 FROM r WHERE role = 'super_admin') THEN 'admin'
              WHEN EXISTS (SELECT 1 FROM r WHERE role = 'teacher') THEN 'tutor'
              ELSE 'student' END;
$$;
CREATE OR REPLACE FUNCTION public.tutor_my_role() RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT public.tutor_role_of(auth.uid()); $$;
CREATE OR REPLACE FUNCTION public.tutor_is_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT public.tutor_role_of(auth.uid()) = 'admin'; $$;
CREATE OR REPLACE FUNCTION public.tutor_is_linked(p_tutor uuid, p_student uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.tutor_role_of(p_tutor) IN ('tutor','admin') AND EXISTS (
    SELECT 1 FROM public.tutor_students ts
    WHERE ts.tutor_id = p_tutor AND ts.student_id = p_student AND ts.status = 'active');
$$;

-- ───── защита связей и ролей ─────
-- RESTRICTIVE-политики действуют поверх любых существующих: назначить себя тьютором
-- чужого ученика или выдать себе роль не получится.
ALTER TABLE public.tutor_students ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tutor_user_roles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS ts_app_read ON public.tutor_students;
CREATE POLICY ts_app_read ON public.tutor_students FOR SELECT TO authenticated
  USING (tutor_id = auth.uid() OR student_id = auth.uid() OR public.tutor_is_admin());
DROP POLICY IF EXISTS ts_app_admin ON public.tutor_students;
CREATE POLICY ts_app_admin ON public.tutor_students FOR ALL TO authenticated
  USING (public.tutor_is_admin()) WITH CHECK (public.tutor_is_admin());
DROP POLICY IF EXISTS ts_app_unlink ON public.tutor_students;
CREATE POLICY ts_app_unlink ON public.tutor_students FOR DELETE TO authenticated
  USING (tutor_id = auth.uid());
DROP POLICY IF EXISTS ts_guard_insert ON public.tutor_students;
CREATE POLICY ts_guard_insert ON public.tutor_students AS RESTRICTIVE FOR INSERT TO authenticated
  WITH CHECK (public.tutor_is_admin());
DROP POLICY IF EXISTS ts_guard_update ON public.tutor_students;
CREATE POLICY ts_guard_update ON public.tutor_students AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.tutor_is_admin()) WITH CHECK (public.tutor_is_admin());
DROP POLICY IF EXISTS ts_guard_delete ON public.tutor_students;
CREATE POLICY ts_guard_delete ON public.tutor_students AS RESTRICTIVE FOR DELETE TO authenticated
  USING (tutor_id = auth.uid() OR public.tutor_is_admin());

DROP POLICY IF EXISTS tur_app_read ON public.tutor_user_roles;
CREATE POLICY tur_app_read ON public.tutor_user_roles FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.tutor_is_admin());
DROP POLICY IF EXISTS tur_guard_insert ON public.tutor_user_roles;
CREATE POLICY tur_guard_insert ON public.tutor_user_roles AS RESTRICTIVE FOR INSERT TO authenticated
  WITH CHECK (public.tutor_is_admin());
DROP POLICY IF EXISTS tur_guard_update ON public.tutor_user_roles;
CREATE POLICY tur_guard_update ON public.tutor_user_roles AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.tutor_is_admin()) WITH CHECK (public.tutor_is_admin());
DROP POLICY IF EXISTS tur_guard_delete ON public.tutor_user_roles;
CREATE POLICY tur_guard_delete ON public.tutor_user_roles AS RESTRICTIVE FOR DELETE TO authenticated
  USING (public.tutor_is_admin());

-- ───── страница «Пользователи» ─────
CREATE OR REPLACE FUNCTION public.tutor_admin_users()
RETURNS TABLE (id uuid, name text, role text, tutors uuid[], students uuid[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p.id, coalesce(nullif(p.display_name,''), p.username, 'Без имени'), public.tutor_role_of(p.id),
    ARRAY(SELECT DISTINCT ts.tutor_id FROM public.tutor_students ts WHERE ts.student_id = p.id AND ts.status = 'active'),
    ARRAY(SELECT DISTINCT ts.student_id FROM public.tutor_students ts WHERE ts.tutor_id = p.id AND ts.status = 'active')
  FROM public.profiles p WHERE public.tutor_is_admin() ORDER BY 2;
$$;

CREATE OR REPLACE FUNCTION public.tutor_admin_set_role(p_user uuid, p_role text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.tutor_is_admin() THEN RAISE EXCEPTION 'Только для администратора'; END IF;
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'Нельзя менять свою роль'; END IF;
  IF p_role NOT IN ('student','teacher','super_admin') THEN RAISE EXCEPTION 'Неверная роль'; END IF;
  DELETE FROM public.tutor_user_roles WHERE user_id = p_user;
  INSERT INTO public.tutor_user_roles (user_id, role) VALUES (p_user, p_role);
END $$;

CREATE OR REPLACE FUNCTION public.tutor_admin_link(p_tutor uuid, p_student uuid, p_linked boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.tutor_is_admin() THEN RAISE EXCEPTION 'Только для администратора'; END IF;
  IF NOT p_linked THEN
    DELETE FROM public.tutor_students WHERE tutor_id = p_tutor AND student_id = p_student;
    RETURN;
  END IF;
  IF public.tutor_role_of(p_tutor) = 'student' OR p_tutor = p_student THEN RAISE EXCEPTION 'Неверные пользователи'; END IF;
  UPDATE public.tutor_students SET status = 'active' WHERE tutor_id = p_tutor AND student_id = p_student;
  IF NOT FOUND THEN INSERT INTO public.tutor_students (tutor_id, student_id) VALUES (p_tutor, p_student); END IF;
END $$;

-- ───── переписка ─────
CREATE TABLE IF NOT EXISTS public.tutor_messages (
  id bigserial PRIMARY KEY,
  tutor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  student_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind text NOT NULL DEFAULT 'text' CHECK (kind IN ('text','call')),  -- 'call' — задел под звонки
  body text NOT NULL CHECK (char_length(btrim(body)) BETWEEN 1 AND 4000),
  created_at timestamptz NOT NULL DEFAULT now(),
  read_at timestamptz,
  CHECK (sender_id IN (tutor_id, student_id))
);
CREATE INDEX IF NOT EXISTS idx_tutor_messages_pair ON public.tutor_messages(tutor_id, student_id, id);
ALTER TABLE public.tutor_messages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.tutor_messages FROM anon, authenticated;
GRANT SELECT ON public.tutor_messages TO authenticated;
GRANT INSERT (tutor_id, student_id, sender_id, body) ON public.tutor_messages TO authenticated;
GRANT USAGE ON SEQUENCE public.tutor_messages_id_seq TO authenticated;
DROP POLICY IF EXISTS messages_read ON public.tutor_messages;
CREATE POLICY messages_read ON public.tutor_messages FOR SELECT
  USING (auth.uid() IN (tutor_id, student_id) AND public.tutor_is_linked(tutor_id, student_id));
DROP POLICY IF EXISTS messages_send ON public.tutor_messages;
CREATE POLICY messages_send ON public.tutor_messages FOR INSERT
  WITH CHECK (sender_id = auth.uid() AND auth.uid() IN (tutor_id, student_id)
              AND public.tutor_is_linked(tutor_id, student_id));

CREATE OR REPLACE FUNCTION public.tutor_mark_read(p_other uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  UPDATE public.tutor_messages SET read_at = now()
  WHERE read_at IS NULL AND sender_id = p_other
    AND ((tutor_id = auth.uid() AND student_id = p_other) OR (student_id = auth.uid() AND tutor_id = p_other));
  UPDATE public.notifications SET is_read = true WHERE user_id = auth.uid() AND type = 'tutor_message';
$$;

-- Список диалогов: имя собеседника, последнее сообщение, непрочитанные.
CREATE OR REPLACE FUNCTION public.tutor_chats()
RETURNS TABLE (other_id uuid, tutor_id uuid, student_id uuid, name text, avatar_url text,
               last_body text, last_at timestamptz, unread bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT * FROM (SELECT DISTINCT ON (ts.tutor_id, ts.student_id) o.id, ts.tutor_id, ts.student_id,
    coalesce(nullif(to_jsonb(p)->>'display_name',''), nullif(to_jsonb(p)->>'full_name',''),
             nullif(to_jsonb(p)->>'username',''), 'Без имени'),
    coalesce(to_jsonb(p)->>'avatar_url', to_jsonb(p)->>'photo_url'),
    last.body, last.created_at AS last_at,
    (SELECT count(*) FROM public.tutor_messages m
      WHERE m.tutor_id = ts.tutor_id AND m.student_id = ts.student_id
        AND m.sender_id = o.id AND m.read_at IS NULL)
  FROM public.tutor_students ts
  CROSS JOIN LATERAL (SELECT CASE WHEN ts.tutor_id = auth.uid() THEN ts.student_id ELSE ts.tutor_id END AS id) o
  LEFT JOIN public.profiles p ON p.id = o.id
  LEFT JOIN LATERAL (SELECT m.body, m.created_at FROM public.tutor_messages m
      WHERE m.tutor_id = ts.tutor_id AND m.student_id = ts.student_id ORDER BY m.id DESC LIMIT 1) last ON true
  WHERE auth.uid() IN (ts.tutor_id, ts.student_id) AND public.tutor_is_linked(ts.tutor_id, ts.student_id)
  ORDER BY ts.tutor_id, ts.student_id) chats
  ORDER BY chats.last_at DESC NULLS LAST, 4;
$$;

-- ───── тесты ─────
-- Дата рождения и согласие родителя: заполняет только тьютор или администратор.
CREATE TABLE IF NOT EXISTS public.tutor_test_access (
  student_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  birth_date date NOT NULL,
  parent_consent boolean NOT NULL DEFAULT false,
  consent_note text NOT NULL DEFAULT '',
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.tutor_test_catalog (
  test_id text PRIMARY KEY,
  min_age integer NOT NULL CHECK (min_age >= 10)
);
CREATE TABLE IF NOT EXISTS public.tutor_test_assignments (
  id bigserial PRIMARY KEY,
  student_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  test_id text NOT NULL REFERENCES public.tutor_test_catalog(test_id) ON DELETE CASCADE,
  assigned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);
CREATE TABLE IF NOT EXISTS public.tutor_test_results (
  id bigserial PRIMARY KEY,
  student_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  test_id text NOT NULL REFERENCES public.tutor_test_catalog(test_id),
  answers jsonb NOT NULL,
  scores jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_tutor_test_results_student ON public.tutor_test_results(student_id, created_at);

CREATE OR REPLACE FUNCTION public.tutor_can_take(p_student uuid, p_test text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tutor_test_access a, public.tutor_test_catalog c
    WHERE a.student_id = p_student AND c.test_id = p_test
      AND extract(year FROM age(a.birth_date)) >= c.min_age
      AND (extract(year FROM age(a.birth_date)) >= 18 OR a.parent_consent));
$$;

ALTER TABLE public.tutor_test_access ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tutor_test_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tutor_test_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tutor_test_results ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.tutor_test_access, public.tutor_test_catalog,
  public.tutor_test_assignments, public.tutor_test_results FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tutor_test_access, public.tutor_test_catalog TO authenticated;
GRANT SELECT, DELETE ON public.tutor_test_assignments, public.tutor_test_results TO authenticated;
GRANT INSERT (student_id, test_id, assigned_by) ON public.tutor_test_assignments TO authenticated;
GRANT INSERT (student_id, test_id, answers, scores) ON public.tutor_test_results TO authenticated;
GRANT USAGE ON SEQUENCE public.tutor_test_assignments_id_seq, public.tutor_test_results_id_seq TO authenticated;

DROP POLICY IF EXISTS test_access_read ON public.tutor_test_access;
CREATE POLICY test_access_read ON public.tutor_test_access FOR SELECT
  USING (student_id = auth.uid() OR public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());
DROP POLICY IF EXISTS test_access_write ON public.tutor_test_access;
CREATE POLICY test_access_write ON public.tutor_test_access FOR ALL
  USING (public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin())
  WITH CHECK (public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());

DROP POLICY IF EXISTS test_catalog_read ON public.tutor_test_catalog;
CREATE POLICY test_catalog_read ON public.tutor_test_catalog FOR SELECT USING (true);
DROP POLICY IF EXISTS test_catalog_admin ON public.tutor_test_catalog;
CREATE POLICY test_catalog_admin ON public.tutor_test_catalog FOR ALL
  USING (public.tutor_is_admin()) WITH CHECK (public.tutor_is_admin());

DROP POLICY IF EXISTS test_assign_read ON public.tutor_test_assignments;
CREATE POLICY test_assign_read ON public.tutor_test_assignments FOR SELECT
  USING (student_id = auth.uid() OR public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());
DROP POLICY IF EXISTS test_assign_add ON public.tutor_test_assignments;
CREATE POLICY test_assign_add ON public.tutor_test_assignments FOR INSERT
  WITH CHECK (assigned_by = auth.uid() AND public.tutor_can_take(student_id, test_id)
              AND (public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin()));
DROP POLICY IF EXISTS test_assign_del ON public.tutor_test_assignments;
CREATE POLICY test_assign_del ON public.tutor_test_assignments FOR DELETE
  USING (public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());

DROP POLICY IF EXISTS test_results_read ON public.tutor_test_results;
CREATE POLICY test_results_read ON public.tutor_test_results FOR SELECT
  USING (student_id = auth.uid() OR public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());
DROP POLICY IF EXISTS test_results_add ON public.tutor_test_results;
CREATE POLICY test_results_add ON public.tutor_test_results FOR INSERT
  WITH CHECK (student_id = auth.uid() AND public.tutor_can_take(student_id, test_id));
DROP POLICY IF EXISTS test_results_del ON public.tutor_test_results;
CREATE POLICY test_results_del ON public.tutor_test_results FOR DELETE
  USING (public.tutor_is_linked(auth.uid(), student_id) OR public.tutor_is_admin());

-- ───── триггеры: отметка о прохождении и уведомления ─────
CREATE OR REPLACE FUNCTION public.tutor_on_message() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE target uuid := CASE WHEN NEW.sender_id = NEW.tutor_id THEN NEW.student_id ELSE NEW.tutor_id END;
BEGIN
  BEGIN  -- общая таблица уведомлений не должна мешать отправке сообщения
    IF NOT EXISTS (SELECT 1 FROM public.notifications n
                   WHERE n.user_id = target AND n.type = 'tutor_message' AND NOT n.is_read) THEN
      INSERT INTO public.notifications (user_id, type, title) VALUES (target, 'tutor_message', 'Новое сообщение от тьютора или ученика');
    END IF;
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS tutor_messages_notify ON public.tutor_messages;
CREATE TRIGGER tutor_messages_notify AFTER INSERT ON public.tutor_messages
  FOR EACH ROW EXECUTE FUNCTION public.tutor_on_message();

CREATE OR REPLACE FUNCTION public.tutor_on_test_result() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.tutor_test_assignments SET completed_at = now()
  WHERE student_id = NEW.student_id AND test_id = NEW.test_id AND completed_at IS NULL;
  BEGIN
    INSERT INTO public.notifications (user_id, type, title)
    SELECT DISTINCT ts.tutor_id, 'tutor_test', 'Ученик прошёл тест'
    FROM public.tutor_students ts WHERE ts.student_id = NEW.student_id AND ts.status = 'active';
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS tutor_test_results_after ON public.tutor_test_results;
CREATE TRIGGER tutor_test_results_after AFTER INSERT ON public.tutor_test_results
  FOR EACH ROW EXECUTE FUNCTION public.tutor_on_test_result();

REVOKE ALL ON FUNCTION public.tutor_role_of(uuid) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.tutor_mark_read(uuid), public.tutor_chats(), public.tutor_can_take(uuid, text),
  public.tutor_my_role(), public.tutor_admin_users(), public.tutor_admin_set_role(uuid, text),
  public.tutor_admin_link(uuid, uuid, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.tutor_mark_read(uuid), public.tutor_chats(), public.tutor_can_take(uuid, text),
  public.tutor_my_role(), public.tutor_admin_users(), public.tutor_admin_set_role(uuid, text),
  public.tutor_admin_link(uuid, uuid, boolean) TO authenticated;

-- мгновенная доставка сообщений
DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.tutor_messages;
EXCEPTION WHEN duplicate_object OR undefined_object THEN NULL;
END $$;

-- @catalog-start (генерируется: node scripts/tests-sql.mjs)
INSERT INTO public.tutor_test_catalog (test_id, min_age) VALUES
  ('motivation', 10),
  ('interests', 10),
  ('organization', 10),
  ('attention', 10),
  ('lessons', 10),
  ('confidence', 10),
  ('personality', 14),
  ('exam', 14),
  ('procrastination', 14),
  ('strategies', 14),
  ('career', 14),
  ('emotions', 14),
  ('stress', 18),
  ('burnout', 18),
  ('balance', 18)
ON CONFLICT (test_id) DO UPDATE SET min_age = EXCLUDED.min_age;
-- @catalog-end
COMMIT;
