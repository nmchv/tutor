/* Переписка тьютор ↔ ученик. Диалог = пара (tutor_id, student_id). Звонки позже — в шапку диалога (.chat-head). */
import { $, S, esc, icon, avatar, toast, empty, ago } from './lib.js';
import { sb } from './config.js';

let timer = null, channel = null, current = null, lastSig = '';

const check = ({ data, error }) => { if (error) throw new Error('Переписка недоступна: ' + error.message); return data || []; };
export const loadChats = async () => check(await sb.rpc('tutor_chats'));

export async function updateChatBadge() {
  try {
    const n = (await loadChats()).reduce((a, c) => a + Number(c.unread), 0);
    document.querySelectorAll('.chat-n').forEach((el) => { el.hidden = !n; el.textContent = n > 9 ? '9+' : n; });
  } catch {}
}

export function leave() {
  clearInterval(timer); timer = null;
  if (channel) sb.removeChannel(channel);
  channel = null; current = null; lastSig = '';
}

const time = (iso) => new Date(iso).toLocaleTimeString('ru-RU', { hour: '2-digit', minute: '2-digit' });
const day = (iso) => new Date(iso).toLocaleDateString('ru-RU', { day: 'numeric', month: 'long' });

export async function view(otherId) {
  const chats = await loadChats();
  const active = chats.find((c) => c.other_id === otherId) || null;
  current = active;
  if (!chats.length) {
    return `<div class="page-head"><div><h1>Сообщения</h1></div></div><section class="panel">${empty(S.me.role === 'student' ? 'Переписка появится, когда вам назначат тьютора.' : 'Переписка появится, когда за вами закрепят учеников.', 'msg')}</section>`;
  }
  const list = chats.map((c) => `<a class="chat-item ${c.other_id === otherId ? 'on' : ''}" href="#/chat/${esc(c.other_id)}">${avatar({ full_name: c.name, photo_url: c.avatar_url }, 'md')}
    <div class="chat-item-text"><b>${esc(c.name)}</b><div class="xs muted">${c.last_body ? esc(c.last_body) : 'Нет сообщений'}</div></div>
    <div class="chat-item-side">${c.last_at ? `<span class="xs muted">${ago(c.last_at)}</span>` : ''}${Number(c.unread) ? `<span class="count">${Number(c.unread)}</span>` : ''}</div></a>`).join('');
  const pane = active ? `<div class="chat-head"><a class="chat-back" href="#/chat" aria-label="К списку диалогов">${icon('back', 20)}</a>${avatar({ full_name: active.name, photo_url: active.avatar_url })}<div><b>${esc(active.name)}</b><div class="xs muted">${active.tutor_id === S.me.id ? 'Ученик' : 'Тьютор'}</div></div></div>
    <div class="chat-log" id="chat-log" aria-live="polite"></div>
    <form class="chat-form" id="chat-form"><textarea name="body" rows="1" maxlength="4000" placeholder="Сообщение…" aria-label="Сообщение" required></textarea><button class="btn primary" type="submit">Отправить</button></form>`
    : empty('Выберите диалог', 'msg');
  return `<section class="chat ${active ? 'has-active' : ''}"><aside class="chat-list">${list}</aside><div class="chat-pane">${pane}</div></section>`;
}

async function refresh() {
  const chat = current, log = $('#chat-log');
  if (!chat || !log) return leave();
  const rows = check(await sb.from('tutor_messages').select('*').eq('tutor_id', chat.tutor_id).eq('student_id', chat.student_id).order('id', { ascending: false }).limit(200)).slice().reverse();
  if (current !== chat) return;
  const sig = rows.map((m) => m.id + (m.read_at ? 'r' : '')).join(',') || 'empty';
  if (sig !== lastSig) {
    const first = !lastSig, atBottom = log.scrollHeight - log.scrollTop - log.clientHeight < 80;
    lastSig = sig;
    let prev = '';
    log.innerHTML = rows.length ? rows.map((m) => {
      const mine = m.sender_id === S.me.id, d = day(m.created_at), sep = d !== prev ? `<div class="chat-day">${d}</div>` : '';
      prev = d;
      return `${sep}<div class="msg ${mine ? 'mine' : ''}"><div class="msg-body">${esc(m.body)}</div><div class="msg-meta">${time(m.created_at)}${mine ? (m.read_at ? ' · прочитано' : ' · отправлено') : ''}</div></div>`;
    }).join('') : '<div class="empty small">Напишите первое сообщение</div>';
    if (first || atBottom) log.scrollTop = log.scrollHeight;
  }
  if (!document.hidden && rows.some((m) => m.sender_id === chat.other_id && !m.read_at)) {
    await sb.rpc('tutor_mark_read', { p_other: chat.other_id });
    updateChatBadge();
  }
}

export function mount() {
  const form = $('#chat-form'), chat = current;
  if (!form || !chat) return;
  const safe = () => refresh().catch(() => {});
  refresh().catch((e) => toast(e.message, true));
  timer = setInterval(safe, 5000); // запасной вариант, если realtime выключен
  channel = sb.channel('chat-' + chat.tutor_id + chat.student_id)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'tutor_messages', filter: `student_id=eq.${chat.student_id}` }, safe)
    .subscribe();
  const area = form.body, button = form.querySelector('button');
  area.onkeydown = (e) => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing && !matchMedia('(pointer:coarse)').matches) { e.preventDefault(); form.requestSubmit(); } };
  form.onsubmit = async (e) => {
    e.preventDefault();
    const body = area.value.trim();
    if (!body || button.disabled) return;
    button.disabled = true;
    const { error } = await sb.from('tutor_messages').insert({ tutor_id: chat.tutor_id, student_id: chat.student_id, sender_id: S.me.id, body });
    button.disabled = false;
    if (error) return toast('Не отправлено: ' + error.message, true);
    area.value = '';
    await safe();
    const log = $('#chat-log'); if (log) log.scrollTop = log.scrollHeight;
    area.focus();
  };
}
