/* Тесты: ученик проходит, тьютор открывает доступ, назначает и смотрит результаты. */
import { $, S, esc, isStaff, toast, empty, bar, fmtDY, confirmBox, formModal } from './lib.js';
import { sb } from './config.js';
import { TESTS, SCALE, testById, questions, score } from './tests-data.js';

const DISCLAIMER = 'Это примерные опросники для разговора об учёбе, а не психологический диагноз.';
const check = ({ data, error }) => { if (error) throw new Error('Тесты недоступны: ' + error.message); return data; };
const sidNow = () => S.sid || S.me.id;
const base = () => (S.sid ? `#/student/${S.sid}/tests` : '#/tests');

export function ageOf(birth, now = new Date()) {
  const b = new Date(birth + 'T00:00:00');
  return now.getFullYear() - b.getFullYear() - (now < new Date(now.getFullYear(), b.getMonth(), b.getDate()) ? 1 : 0);
}
/* Та же логика, что в tutor_can_take() в базе. Возвращает причину блокировки или ''. */
function lockReason(test, access) {
  if (!access) return 'Тьютор ещё не указал дату рождения';
  const age = ageOf(access.birth_date);
  if (age < test.minAge) return `Доступен с ${test.minAge} лет`;
  if (age < 18 && !access.parent_consent) return 'Нужно согласие родителя';
  return '';
}

async function load() {
  const sid = sidNow();
  const [access, assigned, results] = await Promise.all([
    sb.from('tutor_test_access').select('*').eq('student_id', sid).maybeSingle(),
    sb.from('tutor_test_assignments').select('*').eq('student_id', sid).is('completed_at', null),
    sb.from('tutor_test_results').select('*').eq('student_id', sid).order('id', { ascending: false }),
  ]);
  return { access: check(access), assigned: check(assigned) || [], results: check(results) || [] };
}

const levelTag = (sc, v) => {
  const level = v < 40 ? 'низко' : v < 65 ? 'средне' : 'высоко';
  const bad = (sc.good === 'low' && v >= 65) || (sc.good === 'high' && v < 40);
  return `<span class="tag ${bad ? 'warn' : ''}">${level}</span>`;
};
function scaleRows(test, result, previous) {
  return test.scales.map((sc) => {
    const raw = result.scores?.[sc.id];
    if (raw === undefined) return '';
    const v = Math.max(0, Math.min(100, Number(raw) || 0));
    const old = previous?.scores?.[sc.id], delta = old === undefined ? null : v - (Number(old) || 0);
    const text = v >= 65 ? sc.high : v < 40 ? sc.low : 'Средняя выраженность.';
    return `<div class="scale"><div class="row sb"><b>${esc(sc.title)}</b><span class="row" style="gap:8px">${delta ? `<span class="xs muted">${delta > 0 ? '+' : ''}${delta} к прошлому разу</span>` : ''}${levelTag(sc, v)}<b class="small">${v}</b></span></div>${bar(v)}<div class="small muted">${esc(text)}</div></div>`;
  }).join('');
}
const needsSupport = (test, r) => test.scales.some((sc) => (sc.good === 'low' && r.scores?.[sc.id] >= 65) || (test.id === 'lessons' && sc.id === 'safe' && r.scores?.[sc.id] < 40));

export async function view(arg) {
  if (arg?.startsWith('result-')) return resultView(Number(arg.slice(7)));
  const test = arg && testById(arg);
  if (test && !isStaff()) return takeView(test);
  return listView();
}

async function listView() {
  const { access, assigned, results } = await load();
  const staff = isStaff();
  const last = (id) => results.find((r) => r.test_id === id);
  const card = (t) => {
    const lock = lockReason(t, access), done = last(t.id), task = assigned.find((a) => a.test_id === t.id);
    const action = staff
      ? (lock ? '' : task ? `<button class="btn sm" data-act="test-unassign" data-id="${task.id}">Отменить назначение</button>` : `<button class="btn sm" data-act="test-assign" data-id="${t.id}">Назначить</button>`)
      : (lock ? '' : `<a class="btn sm ${task ? 'primary' : ''}" href="#/tests/${t.id}">${done ? 'Пройти ещё раз' : 'Пройти'}</a>`);
    return `<article class="panel test-card ${lock ? 'locked' : ''}"><div class="meta" style="margin:0"><span class="tag accent">${esc(t.category)}</span><span class="tag">${t.minAge}+</span>${task ? '<span class="tag warn">Назначен</span>' : ''}</div>
      <h3>${esc(t.title)}</h3><p class="small muted">${esc(t.about)}</p><div class="xs muted">${questions(t).length} вопросов${done ? ` · пройден ${fmtDY(done.created_at)}` : ''}</div>
      <div class="row wrap test-actions">${lock ? `<span class="xs muted">${esc(lock)}</span>` : action}${done ? `<a class="small" href="${base()}/result-${done.id}">Результат →</a>` : ''}</div></article>`;
  };
  // ученику не показываем тесты не по возрасту; тьютор видит все
  const visible = TESTS.filter((t) => staff || !access || ageOf(access.birth_date) >= t.minAge)
    .sort((a, b) => Number(!!assigned.find((x) => x.test_id === b.id)) - Number(!!assigned.find((x) => x.test_id === a.id)));
  const accessPanel = staff ? `<section class="panel" style="margin-bottom:18px"><div class="row sb wrap"><div><b>Доступ к тестам</b><div class="small muted">${access ? `Возраст: ${ageOf(access.birth_date)} · ${ageOf(access.birth_date) >= 18 ? 'согласие родителя не требуется' : access.parent_consent ? 'согласие родителя получено' : 'нет согласия родителя'}` : 'Укажите дату рождения, чтобы открыть тесты.'}</div></div><button class="btn sm" data-act="test-access">${access ? 'Изменить' : 'Заполнить'}</button></div></section>` : '';
  const history = results.length ? `<section class="panel" style="margin-top:18px"><div class="panel-title"><h2>${staff ? 'Результаты ученика' : 'Мои результаты'}</h2></div><div class="scroll-x"><table class="table"><tbody>${results.map((r) => `<tr><td><a href="${base()}/result-${r.id}">${esc(testById(r.test_id)?.title || r.test_id)}</a></td><td class="small muted">${fmtDY(r.created_at)}</td></tr>`).join('')}</tbody></table></div></section>` : '';
  return `<div class="page-head"><div><div class="eyebrow">Самопознание и учёба</div><h1>Тесты</h1><p class="muted">${DISCLAIMER}${staff ? '' : ' Ответы и результаты видит ваш тьютор.'}</p></div></div>
    ${accessPanel}<div class="grid g3">${visible.map(card).join('')}</div>${history}`;
}

async function takeView(test) {
  const { access } = await load();
  const lock = lockReason(test, access);
  if (lock) return `<section class="panel">${empty(lock, 'file')}<div style="text-align:center"><a class="btn" href="#/tests">К тестам</a></div></section>`;
  return `<div class="page-head"><div><a class="small" href="#/tests">← Все тесты</a><h1>${esc(test.title)}</h1><p class="muted">${esc(test.about)} Правильных и неправильных ответов нет. Результаты увидит ваш тьютор.</p></div></div>
    <form id="test-form" data-test="${test.id}">${questions(test).map((q, i) => `<fieldset class="panel q"><legend class="sr">Вопрос ${i + 1}</legend><p><span class="muted">${i + 1}.</span> ${esc(q.text)}</p><div class="opts">${SCALE.map((label, v) => `<label><input type="radio" name="q${i}" value="${v + 1}" required><span>${label}</span></label>`).join('')}</div></fieldset>`).join('')}
    <button class="btn primary" type="submit">Завершить тест</button></form>`;
}

async function resultView(id) {
  const { results } = await load();
  const r = results.find((x) => x.id === id), test = r && testById(r.test_id);
  if (!test) return `<section class="panel">${empty('Результат не найден', 'file')}</section>`;
  const previous = results.find((x) => x.test_id === r.test_id && x.id < r.id);
  const staff = isStaff();
  const support = needsSupport(test, r) ? `<div class="note" style="margin-bottom:18px">${staff ? 'Есть показатели, на которые стоит обратить внимание. Обсудите их бережно; при сильном или долгом напряжении подключите родителей (для несовершеннолетних) или психолога.' : 'Если сейчас тяжело, расскажите об этом взрослому, которому доверяете, тьютору или психологу. Детский телефон доверия: 8-800-2000-122 (бесплатно).'}</div>` : '';
  const answers = staff && Array.isArray(r.answers) ? `<section class="panel" style="margin-top:18px"><div class="panel-title"><h2>Ответы ученика</h2></div><div class="scroll-x"><table class="table"><tbody>${r.answers.map((a) => `<tr><td>${esc(a.q)}</td><td class="small muted">${esc(SCALE[Number(a.v) - 1] || '—')}</td></tr>`).join('')}</tbody></table></div></section>
    <button class="btn sm danger" data-act="test-del" data-id="${r.id}" style="margin-top:14px">Удалить результат</button>` : '';
  return `<div class="page-head"><div><a class="small" href="${base()}">← Все тесты</a><h1>${esc(test.title)}</h1><p class="muted">${fmtDY(r.created_at)} · ${DISCLAIMER}</p></div></div>
    ${support}<section class="panel">${scaleRows(test, r, previous)}</section>${answers}`;
}

export function mount() {
  const form = $('#test-form');
  if (!form) return;
  form.onsubmit = async (e) => {
    e.preventDefault();
    const test = testById(form.dataset.test), qs = questions(test);
    const values = qs.map((_, i) => Number(new FormData(form).get('q' + i)));
    if (values.some((v) => !v)) return toast('Ответьте на все вопросы', true);
    const button = form.querySelector('button[type=submit]'); button.disabled = true;
    const { data, error } = await sb.from('tutor_test_results').insert({ student_id: S.me.id, test_id: test.id, answers: qs.map((q, i) => ({ q: q.text, v: values[i] })), scores: score(test, values) }).select('id').single();
    if (error) { button.disabled = false; return toast('Не удалось сохранить: ' + error.message, true); }
    location.hash = `#/tests/result-${data.id}`;
  };
}

export const acts = {
  'test-access': async () => {
    const { access } = await load();
    formModal({
      title: 'Доступ к тестам', fields: [
        { name: 'birth_date', label: 'Дата рождения ученика', type: 'date', required: true, value: access?.birth_date || '' },
        { name: 'parent_consent', label: 'Получено согласие родителя (для младше 18 лет)', type: 'checkbox', value: access?.parent_consent },
        { name: 'consent_note', label: 'Кто и когда дал согласие', value: access?.consent_note || '' },
      ],
      async onSubmit(v, close) {
        if (!v.birth_date) throw new Error('Укажите дату рождения');
        check(await sb.from('tutor_test_access').upsert({ ...v, student_id: S.sid, updated_by: S.me.id, updated_at: new Date().toISOString() }));
        close(); toast('Сохранено'); S.refresh();
      },
    });
  },
  'test-assign': async (el) => { check(await sb.from('tutor_test_assignments').insert({ student_id: S.sid, test_id: el.dataset.id, assigned_by: S.me.id })); toast('Тест назначен'); S.refresh(); },
  'test-unassign': async (el) => { check(await sb.from('tutor_test_assignments').delete().eq('id', Number(el.dataset.id))); S.refresh(); },
  'test-del': async (el) => { if (!(await confirmBox('Удалить результат теста?'))) return; check(await sb.from('tutor_test_results').delete().eq('id', Number(el.dataset.id))); location.hash = base(); },
};
