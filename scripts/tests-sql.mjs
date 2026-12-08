// Обновляет список тестов и возрастных ограничений в SQL-миграции по public/tests-data.js
import { readFileSync, writeFileSync } from 'node:fs';
const { TESTS } = await import('data:text/javascript,' + encodeURIComponent(readFileSync(new URL('../public/tests-data.js', import.meta.url), 'utf8')));
const file = new URL('../supabase/migrations/20261208_chat_and_tests.sql', import.meta.url);
const sql = `INSERT INTO public.tutor_test_catalog (test_id, min_age) VALUES\n${TESTS.map((t) => `  ('${t.id}', ${Number(t.minAge)})`).join(',\n')}\nON CONFLICT (test_id) DO UPDATE SET min_age = EXCLUDED.min_age;\n`;
writeFileSync(file, readFileSync(file, 'utf8').replace(/(-- @catalog-start[^\n]*\n)[\s\S]*?(-- @catalog-end)/, (_, a, b) => a + sql + b));
console.log(`Тестов: ${TESTS.length}`);
