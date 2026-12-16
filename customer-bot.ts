// ZEKRI müşteri botu — Supabase Edge Function 'customer-bot'
// Şimdilik Telegram. WhatsApp ve Instagram aynı "converse" çekirdeğine sonra eklenecek.
// Çok salon: her salonun Telegram botu zekri.bot_channels tablosunda (channel 'telegram', account_id = bot id, token).
// Webhook adresi: https://<proje>.supabase.co/functions/v1/customer-bot?bot=<bot id>
// Gizli anahtarlar yalnızca Supabase Secrets ve veritabanında; kodda yok.

const CBOT_SECRET = Deno.env.get("CBOT_SECRET") ?? "";   // Telegram webhook secret_token (tüm salonlar için aynı)
const AI_KEY = Deno.env.get("AI_KEY") ?? "";
const AI_BASE = Deno.env.get("AI_BASE") ?? "https://api.openai.com/v1";
const MODEL = Deno.env.get("AI_MODEL") ?? "gpt-4.1-mini";
const STT_MODEL = Deno.env.get("STT_MODEL") ?? "gpt-4o-mini-transcribe";
const SB_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SB_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

// ---------- veritabanı ----------
async function rpc(fn: string, args: Record<string, unknown>) {
  const headers: Record<string, string> = {
    apikey: SB_KEY, "Content-Type": "application/json",
    "Content-Profile": "zekri", "Accept-Profile": "zekri",
  };
  if (SB_KEY.startsWith("eyJ")) headers.Authorization = `Bearer ${SB_KEY}`;
  const r = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: "POST", headers, body: JSON.stringify(args) });
  const txt = await r.text();
  if (!r.ok) throw new Error(`db ${fn} ${r.status}: ${txt.slice(0, 200)}`);
  return txt ? JSON.parse(txt) : null;
}

// ---------- yapay zekâ ----------
class Limit extends Error {}
async function ai(path: string, init: RequestInit) {
  const r = await fetch(`${AI_BASE}${path}`, { ...init, headers: { Authorization: `Bearer ${AI_KEY}`, ...(init.headers ?? {}) } });
  if (r.status === 429) throw new Limit("limit");
  const j = await r.json();
  if (!r.ok) throw new Error(`ai ${r.status}: ${JSON.stringify(j).slice(0, 200)}`);
  return j;
}
async function transcribe(buf: ArrayBuffer, type = "audio/ogg", name = "voice.ogg") {
  const fd = new FormData();
  fd.append("file", new Blob([buf], { type }), name);
  fd.append("model", STT_MODEL);
  fd.append("response_format", "json");
  const j = await ai("/audio/transcriptions", { method: "POST", body: fd });
  return String(j.text ?? "").trim();
}

const TOOLS = [
  { type: "function", function: {
    name: "free_slots",
    description: "Free appointment times for one service on one day. Optional staff name.",
    parameters: { type: "object", required: ["service", "date"], properties: {
      service: { type: "string" }, date: { type: "string", description: "YYYY-MM-DD" },
      staff: { type: "string", description: "Only if the customer asked for a staff member" } } } } },
  { type: "function", function: {
    name: "book",
    description: "Book an appointment. Only after the customer agreed to the exact service, day and time, and gave name and phone.",
    parameters: { type: "object", required: ["customer_name", "phone", "service", "date", "time"], properties: {
      customer_name: { type: "string" }, phone: { type: "string" }, service: { type: "string" },
      date: { type: "string", description: "YYYY-MM-DD" }, time: { type: "string", description: "HH:MM 24h" },
      staff: { type: "string", description: "Only if the customer chose a staff member" },
      note: { type: "string" } } } } },
  { type: "function", function: {
    name: "my_account",
    description: "The customer's wallet balance, points, packages, gifts/campaigns and upcoming appointments. Needs a verified phone.",
    parameters: { type: "object", properties: {} } } },
  { type: "function", function: {
    name: "handoff",
    description: "Pass the conversation to a salon team member: complaint, health/allergy question, discount request, or a question you cannot answer from the salon info.",
    parameters: { type: "object", required: ["kind", "summary"], properties: {
      kind: { type: "string", enum: ["question", "complaint", "health", "discount", "other"] },
      summary: { type: "string", description: "One or two lines in Turkish for the salon" } } } } },
];

type Salon = {
  business_id: string; token: string | null; name: string; timezone: string; language: string;
  mode: string; info: string | null; services: unknown; staff: unknown;
};
type Chat = { name?: string | null; phone?: string | null; verified?: boolean };
type Ctx = { channel: string; account: string; chatId: string; salon: Salon; chat: Chat; askPhone: () => Promise<void> };

function system(s: Salon, c: Chat) {
  const tz = s.timezone || "Europe/Istanbul";
  const now = new Date();
  const today = now.toLocaleDateString("en-CA", { timeZone: tz });
  const wd = now.toLocaleDateString("en-US", { timeZone: tz, weekday: "long" });
  const hm = now.toLocaleTimeString("en-GB", { timeZone: tz, hour: "2-digit", minute: "2-digit" });
  return `You are the smart assistant of the salon "${s.name}". You talk with customers.
Today is ${wd} ${today}, time ${hm} (${tz}).
Reply in the customer's own language (Turkish, Persian, Arabic, English...). Short, warm, 1-3 lines. No markdown. Prices are in Turkish lira (TL), never toman.
If asked, say you are the salon's smart assistant, not a human.
Salon services (name, minutes, price TL, "from" = starting price): ${JSON.stringify(s.services ?? [])}
Staff: ${JSON.stringify(s.staff ?? [])}
Salon info and rules: ${s.info || "(none)"}
Answer questions only from this information. If you don't know, use handoff; never invent prices, services, times or policies.
Booking: find the service and day, call free_slots, offer 2-4 times. The customer may choose a staff member; otherwise any free one.
Before book, ask for name and phone if unknown, then repeat service, day, time (and staff) in one line and ask for a yes. Call book only after yes.
${s.mode === "confirm" ? "Booked appointments are final." : "After book, say it is a request and the salon will confirm it."}
Wallet, points, packages, gifts: call my_account. If it says the phone is not verified, follow its message.
Complaints, health/allergy, skin or hair diagnosis from photos, discount requests: call handoff and tell the customer the team will contact them.
Convert relative days (bugün, yarın, cuma, فردا) to YYYY-MM-DD. Use only tool results for times and balances.
Known customer: name ${c.name || "unknown"}, phone ${c.phone || "unknown"}${c.verified ? " (verified)" : ""}.`;
}

async function runTool(ctx: Ctx, name: string, a: Record<string, any>) {
  const biz = ctx.salon.business_id;
  if (name === "free_slots") {
    return rpc("cbot_free_slots", { p_biz: biz, p_service: a.service ?? "", p_date: a.date, p_staff: a.staff ?? null });
  }
  if (name === "book") {
    const phone = ctx.chat.verified && ctx.chat.phone ? ctx.chat.phone : (a.phone ?? "");
    const r = await rpc("cbot_book", {
      p_biz: biz, p_name: a.customer_name ?? ctx.chat.name ?? "", p_phone: phone, p_service: a.service ?? "",
      p_date: a.date ?? "", p_time: a.time ?? "", p_staff: a.staff ?? null,
      p_channel: ctx.channel, p_channel_id: ctx.chatId, p_note: a.note ?? null,
    });
    if (r?.ok) {
      await rpc("cbot_chat_set", { p_channel: ctx.channel, p_account: ctx.account, p_chat: ctx.chatId, p_biz: biz,
        p_name: a.customer_name ?? null, p_phone: phone || null, p_verified: null });
      ctx.chat.name = a.customer_name ?? ctx.chat.name;
      if (!ctx.chat.verified) ctx.chat.phone = phone;
    }
    return r;
  }
  if (name === "my_account") {
    if (!ctx.chat.verified && ctx.channel === "telegram") {
      await ctx.askPhone();
      return { ok: false, message: "Phone not verified yet. A 'share phone' button was sent. Ask the customer to tap it, then ask again." };
    }
    return rpc("cbot_customer_info", { p_biz: biz, p_phone: ctx.chat.phone ?? "", p_verified: !!ctx.chat.verified,
      p_name: ctx.chat.name ?? null, p_channel: ctx.channel });
  }
  if (name === "handoff") {
    return rpc("cbot_handoff", { p_biz: biz, p_name: ctx.chat.name ?? null, p_phone: ctx.chat.phone ?? null,
      p_channel: ctx.channel, p_kind: a.kind ?? "other", p_summary: a.summary ?? "" });
  }
  return { ok: false, message: "unknown tool" };
}

// Kanal bağımsız sohbet çekirdeği
async function converse(ctx: Ctx, userText: string, history: { role: string; body: string }[]) {
  const messages: any[] = [{ role: "system", content: system(ctx.salon, ctx.chat) }];
  while (history.length && history[0].role !== "user") history.shift();
  for (const h of history) messages.push({ role: h.role === "model" ? "assistant" : "user", content: h.body });
  messages.push({ role: "user", content: userText });

  let answer = "";
  for (let i = 0; i < 5; i++) {
    const j = await ai("/chat/completions", {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ model: MODEL, messages, tools: TOOLS, tool_choice: "auto", temperature: 0.3 }),
    });
    const m = j?.choices?.[0]?.message ?? { content: "" };
    const calls = m.tool_calls ?? [];
    if (!calls.length) { answer = String(m.content ?? "").trim(); break; }
    messages.push({ role: "assistant", content: m.content ?? "", tool_calls: calls });
    for (const c of calls) {
      let args: Record<string, unknown> = {};
      try { args = JSON.parse(c.function?.arguments || "{}"); } catch { /* boş */ }
      let res: unknown;
      try { res = await runTool(ctx, c.function?.name ?? "", args); }
      catch (e) { console.error(e); res = { ok: false, message: "System error. Apologise and offer handoff." }; }
      messages.push({ role: "tool", tool_call_id: c.id, content: JSON.stringify(res ?? {}) });
    }
  }
  return answer;
}

// ---------- Telegram ----------
async function tg(token: string, method: string, body: Record<string, unknown>) {
  const r = await fetch(`https://api.telegram.org/bot${token}/${method}`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  return r.json();
}

async function telegram(botId: string, msg: any) {
  const salon = (await rpc("cbot_channel", { p_channel: "telegram", p_account: botId })) as Salon | null;
  if (!salon?.token) return;
  const token = salon.token;
  const chatId = String(msg.chat.id);
  const say = (text: string, extra: Record<string, unknown> = {}) =>
    tg(token, "sendMessage", { chat_id: msg.chat.id, text, ...extra });

  const st = await rpc("cbot_chat_get", { p_channel: "telegram", p_account: botId, p_chat: chatId });
  const chat: Chat = st?.chat ?? {};
  const history = (st?.history ?? []) as { role: string; body: string }[];
  const firstName = [msg.from?.first_name, msg.from?.last_name].filter(Boolean).join(" ") || null;
  const biz = salon.business_id;

  // "Numaramı paylaş" butonundan gelen telefon: yalnızca kendi numarasıysa doğrulanır
  if (msg.contact) {
    const own = msg.contact.user_id && msg.from?.id && msg.contact.user_id === msg.from.id;
    if (!own) return say("Lütfen kendi numaranızı paylaşın. / Please share your own number.");
    const phone = String(msg.contact.phone_number ?? "");
    await rpc("cbot_chat_set", { p_channel: "telegram", p_account: botId, p_chat: chatId, p_biz: biz,
      p_name: chat.name ?? firstName, p_phone: phone, p_verified: true });
    chat.phone = phone; chat.verified = true; chat.name = chat.name ?? firstName;
  }

  let userText = String(msg.text ?? msg.caption ?? "").trim();
  if (msg.contact) userText = "(I shared my phone number. Continue with what I asked before.)";
  let heard = "";
  const audio = msg.voice ?? msg.audio;
  await tg(token, "sendChatAction", { chat_id: msg.chat.id, action: "typing" });
  if (audio) {
    if ((audio.duration ?? 0) > 120) return say("Sesli mesaj en fazla 2 dakika olabilir.");
    const f = await tg(token, "getFile", { file_id: audio.file_id });
    const buf = await (await fetch(`https://api.telegram.org/file/bot${token}/${f.result.file_path}`)).arrayBuffer();
    heard = await transcribe(buf);
    if (!heard) return say("Sesi anlayamadım, tekrar yazar mısınız?");
    userText = heard;
  }
  if (/^\/start/.test(userText)) userText = "Hello";
  if (!userText) return say("Yazılı veya sesli mesaj gönderebilirsiniz.");
  if (!st?.chat) {
    await rpc("cbot_chat_set", { p_channel: "telegram", p_account: botId, p_chat: chatId, p_biz: biz,
      p_name: firstName, p_phone: null, p_verified: null });
    chat.name = firstName;
  }

  let askedPhone = false;
  const ctx: Ctx = { channel: "telegram", account: botId, chatId, salon, chat,
    askPhone: async () => { askedPhone = true; } };
  const answer = (await converse(ctx, userText, history)) || "Bir sorun oldu, tekrar dener misiniz?";

  await rpc("cbot_log_add", { p_channel: "telegram", p_account: botId, p_chat: chatId, p_biz: biz, p_role: "user", p_body: userText });
  await rpc("cbot_log_add", { p_channel: "telegram", p_account: botId, p_chat: chatId, p_biz: biz, p_role: "model", p_body: answer });

  const extra = askedPhone
    ? { reply_markup: { keyboard: [[{ text: "📱 Numaramı paylaş / Share my number", request_contact: true }]],
        resize_keyboard: true, one_time_keyboard: true } }
    : (msg.contact ? { reply_markup: { remove_keyboard: true } } : {});
  return say(heard ? `🎤 “${heard}”\n${answer}` : answer, extra);
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const bot = url.searchParams.get("bot") ?? "";
  if (req.method !== "POST" || !CBOT_SECRET || req.headers.get("x-telegram-bot-api-secret-token") !== CBOT_SECRET || !bot) {
    return new Response("forbidden", { status: 403 });
  }
  let upd: any = null;
  try { upd = await req.json(); } catch { return new Response("ok"); }
  const msg = upd?.message;
  if (msg?.chat?.type === "private") {
    try { await telegram(bot, msg); } catch (e) {
      console.error(e);
      const salon = await rpc("cbot_channel", { p_channel: "telegram", p_account: bot }).catch(() => null);
      if (salon?.token) {
        const t = e instanceof Limit ? "Şu an yoğunuz, lütfen biraz sonra tekrar yazın." : "Şu an bir sorun oldu, biraz sonra tekrar yazın.";
        await tg(salon.token, "sendMessage", { chat_id: msg.chat.id, text: t }).catch(() => {});
      }
    }
  }
  return new Response("ok");
});
      
