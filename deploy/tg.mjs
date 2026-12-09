// Telegram 通知器：token 从标准输入读，绝不打印、不落盘。
// 用法：
//   printf '%s' "$DSH_SECRET_TELEGRAM_BOT_TOKEN" | node tools/tg.mjs who
//   printf '%s' "$DSH_SECRET_TELEGRAM_BOT_TOKEN" | node tools/tg.mjs send "正文"
// chat_id 存在 tools/.tg-chat（纯数字，不含密钥）。
import fs from 'node:fs';
import path from 'node:path';

const CHAT_FILE = path.join(process.cwd(), 'tools', '.tg-chat');

let raw = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (d) => (raw += d));
process.stdin.on('end', async () => {
  const TOKEN = raw.trim();
  if (!TOKEN) {
    console.log('TOKEN_MISSING');
    process.exit(2);
  }
  const base = `https://api.telegram.org/bot${TOKEN}`;
  const safe = (s) => String(s || '').split(TOKEN).join('<token>');
  const cmd = process.argv[2];

  try {
    if (cmd === 'who') {
      const r = await fetch(`${base}/getUpdates?limit=20`);
      const j = await r.json();
      if (!j.ok) {
        console.log('FAIL ' + safe(j.description));
        process.exit(3);
      }
      const seen = new Map();
      for (const u of j.result || []) {
        const m = u.message || u.edited_message || u.channel_post;
        if (!m || !m.chat) continue;
        seen.set(String(m.chat.id), { id: m.chat.id, name: m.chat.first_name || m.chat.title || '', user: m.from && m.from.username });
      }
      if (!seen.size) {
        console.log('NO_UPDATES（先在那个 bot 里发一句话，比如 hi）');
        process.exit(0);
      }
      for (const v of seen.values()) {
        console.log(`CHAT ${v.id}  name=${v.name}  user=${v.user || '-'}`);
      }
      const ids = [...seen.keys()];
      if (ids.length === 1) {
        fs.writeFileSync(CHAT_FILE, ids[0] + '\n');
        console.log('SAVED ' + CHAT_FILE + ' = ' + ids[0]);
      } else {
        console.log('多个会话，不自动选；用 id 手动填进 ' + CHAT_FILE);
      }
      process.exit(0);
    }

    if (cmd === 'send') {
      const text = process.argv.slice(3).join(' ');
      if (!text) {
        console.log('EMPTY_TEXT');
        process.exit(2);
      }
      let chat = '';
      try {
        chat = fs.readFileSync(CHAT_FILE, 'utf8').trim();
      } catch {
        console.log('NO_CHAT_FILE（先跑 who）');
        process.exit(2);
      }
      const r = await fetch(`${base}/sendMessage`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ chat_id: chat, text, disable_web_page_preview: true }),
      });
      const j = await r.json();
      if (j.ok) {
        console.log('SENT message_id=' + j.result.message_id);
        process.exit(0);
      }
      console.log('FAIL ' + safe(j.description));
      process.exit(3);
    }

    console.log('用法: who | send "正文"');
    process.exit(2);
  } catch (e) {
    console.log('ERR ' + safe(e && e.message));
    process.exit(4);
  }
});
