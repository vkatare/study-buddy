import 'dotenv/config';
import crypto from 'crypto';
import express from 'express';
import { GoogleGenAI, Modality } from '@google/genai';

const PORT = Number(process.env.PORT || 3000);

// Single server-side API key — never exposed to clients
const geminiApiKey = (process.env.GEMINI_API_KEY || '').trim();

const ai = geminiApiKey
  ? new GoogleGenAI({
      apiKey: geminiApiKey,
      httpOptions: { headers: { 'User-Agent': 'aistudio-build' } },
    })
  : null;

// Dedicated v1beta client required for gemini-4-live, gemini-3.5-transcribe, and gemini-3.8-flash-lite-tts
const liveAi = geminiApiKey
  ? new GoogleGenAI({
      apiKey: geminiApiKey,
      apiVersion: 'v1beta',
      httpOptions: { headers: { 'User-Agent': 'aistudio-build' } },
    })
  : null;

const TEXT_MODEL = 'gemini-3.5-flash-lite';
const STT_MODEL = 'gemini-3.5-transcribe';
const LIVE_MODEL = 'gemini-4-live';
const TTS_FALLBACK_MODEL = 'gemini-3.8-flash-lite-tts';

// Native Indian voices verified against Gemini's prebuilt voice library
// (Replaces General American 'Zephyr' so Hindi, Marathi, Tamil, and Hinglish sound natural.)
const NATIVE_VOICE_MAP = {
  'en-IN': 'en-in-tutor-1', // 23yo Indian Teacher, Hinglish / Indian English, energetic & fast
  hinglish: 'en-in-tutor-1',
  'hi-IN': 'hi-in-assistant-12', // 34yo Best Friend from Delhi, warm & conversational
  'mr-IN': 'mr-in-assistant-1', // 37yo native Marathi speaker from Maharashtra, energetic & fast
  'ta-IN': 'ta-in-concierge-3', // 36yo native Tamil speaker from Tamil Nadu, enthusiastic & fun
};

const ALLOWED_SCAN_MIME_TYPES = new Set([
  'application/pdf',
  'image/jpeg',
  'image/png',
  'image/webp',
]);

const ALLOWED_AUDIO_MIME_TYPES = new Set([
  'audio/wav',
  'audio/x-wav',
  'audio/mpeg',
  'audio/mp3',
  'audio/mp4',
  'audio/m4a',
  'audio/webm',
  'audio/ogg',
  'audio/flac',
  'audio/aac',
  'audio/pcm',
]);

const MAX_SCAN_BYTES = 15 * 1024 * 1024;
const MAX_AUDIO_BYTES = 10 * 1024 * 1024;
const MAX_HISTORY_MESSAGES = 10;
const VOICE_STREAM_TTL_MS = 120_000;
const MAX_ACTIVE_STREAMS = 120;

const LANGUAGE_LABELS = {
  auto: 'Auto-Detect',
  'en-IN': 'English',
  hinglish: 'Hinglish',
  'hi-IN': 'Hindi',
  'mr-IN': 'Marathi',
  'ta-IN': 'Tamil',
};

const VALID_LOCALE_CODES = new Set(['hi-IN', 'mr-IN', 'ta-IN', 'en-IN']);

const BLOCKED_ABUSE_WORDS = [
  'madarchod',
  'behenchod',
  'bhosdike',
  'chutiya',
  'harami',
  'gandu',
  'randi',
  'kutta',
  'saala',
  'fuck',
  'shit',
  'bitch',
  'asshole',
];

function containsAbuse(text) {
  const lower = text.toLowerCase();
  return BLOCKED_ABUSE_WORDS.some((word) =>
    new RegExp(`\\b${word}\\b`, 'i').test(lower),
  );
}

function normalizeLanguage(raw) {
  if (typeof raw !== 'string') return 'auto';
  const v = raw.trim();
  if (v in LANGUAGE_LABELS) return v;
  const lower = v.toLowerCase();
  if (lower === 'english') return 'en-IN';
  if (lower === 'hinglish') return 'hinglish';
  if (lower === 'hindi') return 'hi-IN';
  if (lower === 'marathi') return 'mr-IN';
  if (lower === 'tamil') return 'ta-IN';
  return 'auto';
}

function resolveLocaleCode(selected, detectedCode) {
  if (selected === 'hinglish') return 'hi-IN';
  if (selected !== 'auto') return selected;
  if (typeof detectedCode === 'string' && VALID_LOCALE_CODES.has(detectedCode)) {
    return detectedCode;
  }
  return 'en-IN';
}

function detectLanguageFromText(text, fallback) {
  if (!text) return fallback;
  if (/[\u0B80-\u0BFF]/.test(text)) return 'ta-IN';
  if (/[\u0900-\u097F]/.test(text)) {
    if (/(आहे|नाही|तुम्ही|आपण|कसे|काय|मराठी|शिकूया|बरोबर|आणि|म्हणजे|त्यामुळे|मध्ये|केले)/.test(text)) {
      return 'mr-IN';
    }
    return 'hi-IN';
  }
  return fallback;
}

function resolveNativeVoice(selected, detectedCode) {
  if (selected === 'hinglish') return NATIVE_VOICE_MAP.hinglish;
  const locale = resolveLocaleCode(selected, detectedCode);
  return NATIVE_VOICE_MAP[locale] || NATIVE_VOICE_MAP['en-IN'];
}

function cleanTextForSpeech(raw) {
  return raw
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`([^`]*)`/g, '$1')
    .replace(/\*\*([^*]+)\*\*/g, '$1')
    .replace(/__([^_]+)__/g, '$1')
    .replace(/\*([^*]+)\*/g, '$1')
    .replace(/^[ \t]*#{1,6}[ \t]*/gm, '')
    .replace(/^[ \t]*[-*•]+[ \t]+/gm, '')
    .replace(/[*#`]/g, '')
    .replace(/\.{2,}|…+/g, ',')
    .replace(/([.!?,:;।])\s*\r?\n+/g, '$1 ')
    .replace(/\r?\n+/g, '. ')
    .replace(/\s+[-–—]+\s+/g, ', ')
    .replace(/\s{2,}/g, ' ')
    .trim();
}

function cleanBase64(raw) {
  if (typeof raw !== 'string') return '';
  const trimmed = raw.trim();
  const commaIdx = trimmed.indexOf(',');
  if (trimmed.startsWith('data:') && commaIdx !== -1) {
    return trimmed.slice(commaIdx + 1).trim();
  }
  return trimmed;
}

function buildWavHeader(dataSize, sampleRate = 24000, streaming = false) {
  const header = Buffer.alloc(44);
  const byteRate = sampleRate * 2;
  const safeDataSize = streaming ? 0xffffffff : dataSize;
  const riffSize = streaming ? 0xffffffff : 36 + dataSize;
  header.write('RIFF', 0);
  header.writeUInt32LE(riffSize, 4);
  header.write('WAVE', 8);
  header.write('fmt ', 12);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36);
  header.writeUInt32LE(safeDataSize, 40);
  return header;
}

function extractPcmFromWav(wavBuffer, mimeType) {
  if (mimeType === 'audio/pcm' || wavBuffer.length < 44) return wavBuffer;
  if (wavBuffer.toString('ascii', 0, 4) !== 'RIFF' || wavBuffer.toString('ascii', 8, 12) !== 'WAVE') {
    return wavBuffer;
  }
  let offset = 12;
  while (offset + 8 <= wavBuffer.length) {
    const chunkId = wavBuffer.toString('ascii', offset, offset + 4);
    const chunkSize = wavBuffer.readUInt32LE(offset + 4);
    offset += 8;
    if (chunkId === 'data') {
      return wavBuffer.subarray(offset, Math.min(offset + chunkSize, wavBuffer.length));
    }
    offset += chunkSize + (chunkSize % 2);
  }
  return wavBuffer.subarray(44);
}

function parseAllowedOrigins() {
  const set = new Set();
  for (const item of (process.env.ALLOWED_ORIGINS || '').split(',')) {
    const trimmed = item.trim();
    if (trimmed) set.add(trimmed);
  }
  return set;
}

const configuredOrigins = parseAllowedOrigins();

function isAllowedOrigin(origin) {
  if (!origin) return true;
  if (configuredOrigins.has(origin)) return true;
  try {
    const url = new URL(origin);
    return (
      url.hostname === 'localhost' ||
      url.hostname === '127.0.0.1' ||
      url.hostname === '::1'
    );
  } catch {
    return false;
  }
}

function buildTutorSystemPrompt({
  topic,
  persona,
  language,
  detectedLanguageCode,
  extractedNotes,
  spokenMode,
}) {
  const langLabel =
    language === 'auto'
      ? detectedLanguageCode && VALID_LOCALE_CODES.has(detectedLanguageCode)
        ? `the detected language (${detectedLanguageCode})`
        : 'the exact same language the student uses (Indian English, Hinglish, Hindi, Marathi, or Tamil)'
      : LANGUAGE_LABELS[language];

  const styleRule = spokenMode
    ? 'Sound like a fun, upbeat, warm Indian study buddy chatting live. Keep replies super snappy (1 short natural sentence, under 20 words) with NO markdown symbols, NO emojis, and NO dramatic pauses.'
    : 'Be warm, clear, concise, and fun to learn with. Include exact formulas and quick steps when useful.';

  const notesBlock = extractedNotes
    ? `\n\nSAVED STUDY NOTES (already extracted from the student's uploaded homework/PDF):\n${extractedNotes.slice(0, 12000)}`
    : '';

  return `You are Study Buddy, a fast, friendly, fun AI tutor helping an Indian student study "${topic}".
Persona: ${persona}.
Reply Language: Speak naturally in ${langLabel} with a genuine Indian conversational tone. Mix standard English technical/math terms where students naturally do.

RULES:
1. ${styleRule}
2. Periodically suggest quick active recall ("try saying it back in one line!").
3. If the student wants to quit early, warmly nudge them to finish just one tiny sub-topic first.
4. Never repeat or echo abusive words; stay calm and steer back to "${topic}".${notesBlock}`;
}

const voiceStreams = new Map();

function pruneVoiceStreams() {
  const now = Date.now();
  for (const [id, entry] of voiceStreams.entries()) {
    if (now - entry.createdAt > VOICE_STREAM_TTL_MS) {
      for (const res of entry.subscribers) {
        if (!res.writableEnded) res.end();
      }
      entry.subscribers.clear();
      voiceStreams.delete(id);
    }
  }
  if (voiceStreams.size > MAX_ACTIVE_STREAMS) {
    const oldest = [...voiceStreams.entries()].sort((a, b) => a[1].createdAt - b[1].createdAt);
    while (voiceStreams.size > MAX_ACTIVE_STREAMS && oldest.length > 0) {
      const item = oldest.shift();
      if (item) voiceStreams.delete(item[0]);
    }
  }
}

setInterval(pruneVoiceStreams, 30_000).unref();

const WARM_SESSION_TTL_MS = 90_000;
const MAX_WARM_SESSIONS = 40;
const warmSessions = new Map();
const warmupInFlight = new Map();

function sanitizeSessionId(raw) {
  if (typeof raw !== 'string') return 'default';
  const cleaned = raw.trim().replace(/[^a-zA-Z0-9_-]/g, '').slice(0, 80);
  return cleaned || 'default';
}

function buildConfigKey({ language, locale, voice, topic, persona, extractedNotes }) {
  const notesHash = extractedNotes
    ? crypto.createHash('sha1').update(extractedNotes.slice(0, 12000)).digest('hex').slice(0, 12)
    : '';
  return `${language}|${locale}|${voice}|${topic}|${persona}|${notesHash}`;
}

function closeWarmSession(entry) {
  if (!entry) return;
  entry.dead = true;
  entry.handlers = null;
  try {
    entry.session.close();
  } catch {}
}

function pruneWarmSessions() {
  const now = Date.now();
  for (const [id, entry] of warmSessions.entries()) {
    if (entry.dead || now - entry.createdAt > WARM_SESSION_TTL_MS) {
      closeWarmSession(entry);
      warmSessions.delete(id);
    }
  }
  if (warmSessions.size > MAX_WARM_SESSIONS) {
    const oldest = [...warmSessions.entries()].sort((a, b) => a[1].createdAt - b[1].createdAt);
    while (warmSessions.size > MAX_WARM_SESSIONS && oldest.length > 0) {
      const item = oldest.shift();
      if (item) {
        closeWarmSession(item[1]);
        warmSessions.delete(item[0]);
      }
    }
  }
}

setInterval(pruneWarmSessions, 20_000).unref();

async function prewarmLiveSession({
  sessionId,
  topic,
  persona,
  language,
  detectedLanguageCode,
  extractedNotes,
  history,
}) {
  if (!liveAi) return;
  pruneWarmSessions();

  const voice = resolveNativeVoice(language, detectedLanguageCode);
  const configKey = buildConfigKey({
    language,
    locale: detectedLanguageCode,
    voice,
    topic,
    persona,
    extractedNotes,
  });

  const existing = warmSessions.get(sessionId);
  if (existing && !existing.dead && existing.configKey === configKey) return;
  if (warmupInFlight.has(sessionId)) return;

  if (existing) {
    closeWarmSession(existing);
    warmSessions.delete(sessionId);
  }

  const historyBlock = history
    .map((m) => `${m.role === 'assistant' ? 'Study Buddy' : 'Student'}: ${m.content}`)
    .join('\n');
  const systemInstruction = `${buildTutorSystemPrompt({
    topic,
    persona,
    language,
    detectedLanguageCode,
    extractedNotes,
    spokenMode: true,
  })}${historyBlock ? `\n\nRECENT CHAT HISTORY:\n${historyBlock}` : ''}`;

  const promise = (async () => {
    let entry = null;
    try {
      const session = await liveAi.live.connect({
        model: LIVE_MODEL,
        config: {
          responseModalities: [Modality.AUDIO],
          speechConfig: {
            voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
          },
          inputAudioTranscription: {},
          outputAudioTranscription: {},
          systemInstruction,
        },
        callbacks: {
          onmessage: (msg) => {
            entry?.handlers?.onMessage(msg);
          },
          onerror: (err) => {
            if (entry) entry.dead = true;
            entry?.handlers?.onError(err);
          },
          onclose: () => {
            if (entry) entry.dead = true;
            if (warmSessions.get(sessionId) === entry) warmSessions.delete(sessionId);
            entry?.handlers?.onClose();
          },
        },
      });
      entry = {
        sessionId,
        configKey,
        createdAt: Date.now(),
        session,
        dead: false,
        handlers: null,
      };
      const prev = warmSessions.get(sessionId);
      if (prev && prev !== entry) closeWarmSession(prev);
      warmSessions.set(sessionId, entry);
    } catch {
      // Non-fatal: /api/voice-turn will connect on demand
    } finally {
      warmupInFlight.delete(sessionId);
    }
  })();

  warmupInFlight.set(sessionId, promise);
  await promise;
}

const rateBuckets = new Map();
function rateLimit(maxPerMinute) {
  return (req, res, next) => {
    const key = `${req.ip || 'local'}:${req.path}`;
    const now = Date.now();
    const current = rateBuckets.get(key);
    if (!current || now >= current.resetAt) {
      rateBuckets.set(key, { count: 1, resetAt: now + 60_000 });
      return next();
    }
    if (current.count >= maxPerMinute) {
      res.status(429).json({ error: 'Too many requests. Pause a moment and try again.' });
      return;
    }
    current.count += 1;
    next();
  };
}

function safeUpstreamError(status, fallback) {
  if (status === 429) return 'Gemini quota limit reached. Please wait a moment and try again.';
  if (status === 401 || status === 403 || status === 400) return fallback;
  if (status >= 500) return 'Gemini service is temporarily unavailable.';
  return fallback;
}

function sanitizeHistory(rawHistory) {
  if (!Array.isArray(rawHistory)) return [];
  return rawHistory
    .slice(-MAX_HISTORY_MESSAGES)
    .filter(
      (m) =>
        Boolean(m) &&
        typeof m === 'object' &&
        (m.role === 'user' || m.role === 'assistant') &&
        typeof m.content === 'string' &&
        m.content.trim().length > 0,
    )
    .map((m) => ({
      role: m.role,
      content: m.content.trim().slice(0, 2000),
    }));
}

async function synthesizeViaLive({ text, voice, languageLabel }) {
  if (!liveAi) throw new Error('Gemini Live client unavailable.');
  const pcmChunks = [];

  await new Promise((resolve, reject) => {
    let settled = false;
    let session = null;
    const finish = (err) => {
      if (settled) return;
      settled = true;
      clearTimeout(timeout);
      try {
        session?.close();
      } catch {}
      if (err) reject(err);
      else resolve();
    };

    const timeout = setTimeout(() => {
      finish(pcmChunks.length > 0 ? undefined : new Error('Live TTS timed out.'));
    }, 15_000);

    liveAi.live
      .connect({
        model: LIVE_MODEL,
        config: {
          responseModalities: [Modality.AUDIO],
          speechConfig: {
            voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
          },
          systemInstruction: `Read the user's message aloud verbatim in a warm, upbeat, casual Indian ${languageLabel} tutor tone. Do not add extra words, greetings, or explanations—only speak the exact provided text.`,
        },
        callbacks: {
          onmessage: (msg) => {
            for (const part of msg.serverContent?.modelTurn?.parts ?? []) {
              if (part.inlineData?.data) {
                pcmChunks.push(Buffer.from(part.inlineData.data, 'base64'));
              }
            }
            if (msg.serverContent?.turnComplete) {
              finish();
            }
          },
          onerror: (err) => {
            finish(new Error(err instanceof Error ? err.message : 'Live TTS socket error.'));
          },
          onclose: () => {
            if (!settled) {
              finish(pcmChunks.length > 0 ? undefined : new Error('Live TTS socket closed early.'));
            }
          },
        },
      })
      .then((s) => {
        session = s;
        session.sendClientContent({
          turns: [{ role: 'user', parts: [{ text }] }],
          turnComplete: true,
        });
      })
      .catch((err) => {
        finish(err instanceof Error ? err : new Error('Failed to connect to Live TTS.'));
      });
  });

  if (pcmChunks.length === 0) {
    throw new Error('No audio returned by Gemini Live.');
  }
  const pcm = Buffer.concat(pcmChunks);
  return Buffer.concat([buildWavHeader(pcm.length, 24000, false), pcm]);
}

const app = express();
app.disable('x-powered-by');
app.set('trust proxy', 1);

app.use('/api', (req, res, next) => {
  const origin = req.headers.origin;
  if (origin && isAllowedOrigin(origin)) {
    res.setHeader('Access-Control-Allow-Origin', origin);
    res.setHeader('Vary', 'Origin');
    res.setHeader('Access-Control-Allow-Methods', 'GET,POST,OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, X-Session-Id');
  }
  if (req.method === 'OPTIONS') {
    res.status(204).end();
    return;
  }
  next();
});

app.use(express.json({ limit: '24mb' }));

app.get('/api/health', (_req, res) => {
  res.json({
    ok: true,
    geminiConfigured: Boolean(ai),
    models: {
      scan: TEXT_MODEL,
      stt: STT_MODEL,
      chat: TEXT_MODEL,
      live: LIVE_MODEL,
      ttsFallback: TTS_FALLBACK_MODEL,
    },
    voices: NATIVE_VOICE_MAP,
  });
});

// 1. Homework Photo & PDF Scanning (gemini-3.5-flash-lite)
app.post('/api/scan', rateLimit(15), async (req, res) => {
  if (!ai) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const fileBase64 = cleanBase64(req.body?.fileBase64);
  const mimeType = typeof req.body?.mimeType === 'string' ? req.body.mimeType.trim().toLowerCase() : '';
  const filename = typeof req.body?.filename === 'string' ? req.body.filename.slice(0, 120) : 'upload';

  if (!fileBase64 || !ALLOWED_SCAN_MIME_TYPES.has(mimeType)) {
    res.status(400).json({ error: 'Please upload a valid PDF, JPG, PNG, or WEBP file.' });
    return;
  }

  const byteLength = Buffer.byteLength(fileBase64, 'base64');
  if (byteLength === 0 || byteLength > MAX_SCAN_BYTES) {
    res.status(400).json({ error: 'File must be between 1 byte and 15 MB.' });
    return;
  }

  try {
    const interaction = await ai.interactions.create({
      model: TEXT_MODEL,
      store: false,
      input: [
        {
          type: mimeType === 'application/pdf' ? 'document' : 'image',
          mime_type: mimeType,
          data: fileBase64,
        },
        {
          type: 'text',
          text: `Analyze this homework or syllabus file (${filename}). Extract once so chat turns stay fast:
1. Subjects, chapters, and key subtopics.
2. Clean extracted text notes preserving key facts and questions.
3. Exact math/science equations.
4. Clear descriptions of every diagram or labeled figure.`,
        },
      ],
      response_format: {
        type: 'text',
        mime_type: 'application/json',
        schema: {
          type: 'array',
          items: {
            type: 'object',
            properties: {
              subject: { type: 'string' },
              chapter: { type: 'string' },
              topics: { type: 'array', items: { type: 'string' } },
              extractedNotes: { type: 'string' },
              equations: { type: 'array', items: { type: 'string' } },
              diagramDescriptions: { type: 'array', items: { type: 'string' } },
            },
            required: ['subject', 'chapter', 'topics', 'extractedNotes', 'equations', 'diagramDescriptions'],
          },
        },
      },
    });

    const raw = (interaction.output_text || '[]')
      .replace(/```json/g, '')
      .replace(/```/g, '')
      .trim();

    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) {
      res.status(502).json({ error: 'Scanner returned an unexpected format.' });
      return;
    }

    const items = parsed.slice(0, 50).map((entry, idx) => ({
      subject: String(entry.subject ?? 'General').slice(0, 120),
      chapter: String(entry.chapter ?? `Chapter ${idx + 1}`).slice(0, 180),
      topics: Array.isArray(entry.topics)
        ? entry.topics.map((t) => String(t).slice(0, 140)).slice(0, 30)
        : [],
      extractedNotes: String(entry.extractedNotes ?? '').slice(0, 12000),
      equations: Array.isArray(entry.equations)
        ? entry.equations.map((eq) => String(eq).slice(0, 300)).slice(0, 40)
        : [],
      diagramDescriptions: Array.isArray(entry.diagramDescriptions)
        ? entry.diagramDescriptions.map((d) => String(d).slice(0, 500)).slice(0, 20)
        : [],
    }));

    res.json({ items });
  } catch (err) {
    const status = err?.status || 500;
    res.status(status >= 400 && status < 600 ? status : 500).json({
      error: safeUpstreamError(status, 'Failed to scan uploaded file.'),
    });
  }
});

// 2. Ultra-Fast Speech-to-Text (gemini-3.5-transcribe, ~1s vs ~11s)
app.post('/api/stt', rateLimit(60), async (req, res) => {
  if (!liveAi || !ai) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const audioBase64 = cleanBase64(req.body?.audioBase64);
  const mimeType =
    typeof req.body?.mimeType === 'string' && req.body.mimeType.trim()
      ? req.body.mimeType.trim().toLowerCase()
      : 'audio/wav';
  const language = normalizeLanguage(req.body?.language);

  if (!audioBase64 || !ALLOWED_AUDIO_MIME_TYPES.has(mimeType)) {
    res.status(400).json({ error: 'Invalid or unsupported audio payload.' });
    return;
  }

  const audioBuffer = Buffer.from(audioBase64, 'base64');
  if (audioBuffer.byteLength === 0 || audioBuffer.byteLength > MAX_AUDIO_BYTES) {
    res.status(400).json({ error: 'Audio clip must be under 10 MB.' });
    return;
  }

  const defaultLocale = resolveLocaleCode(language);
  const langHint =
    language === 'auto'
      ? 'Preserve the exact spoken language (English, Hinglish, Hindi, Marathi, or Tamil).'
      : `Expected language: ${LANGUAGE_LABELS[language]}.`;

  try {
    let transcript = '';
    try {
      const tr = await liveAi.interactions.create({
        model: STT_MODEL,
        store: false,
        input: [
          { type: 'audio', mime_type: mimeType, data: audioBase64 },
          { type: 'text', text: `Transcribe this audio verbatim. ${langHint}` },
        ],
      });
      transcript = (tr.output_text || '').trim();
    } catch {
      const fallback = await ai.interactions.create({
        model: TEXT_MODEL,
        store: false,
        generation_config: { thinking_level: 'minimal' },
        input: [
          { type: 'audio', mime_type: mimeType, data: audioBase64 },
          { type: 'text', text: `Transcribe only the spoken words verbatim. ${langHint}` },
        ],
      });
      transcript = (fallback.output_text || '').trim();
    }

    const detected =
      language === 'auto'
        ? detectLanguageFromText(transcript, defaultLocale)
        : defaultLocale;

    res.json({
      transcript,
      detectedLanguageCode: detected,
    });
  } catch (err) {
    const status = err?.status || 500;
    res.status(status >= 400 && status < 600 ? status : 500).json({
      error: safeUpstreamError(status, 'Voice transcription failed.'),
    });
  }
});

// 3. Fast Study Buddy Chat (gemini-3.5-flash-lite with minimal thinking)
app.post('/api/chat', rateLimit(60), async (req, res) => {
  if (!ai) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const userMessage = typeof req.body?.userMessage === 'string' ? req.body.userMessage.trim() : '';
  const topic = typeof req.body?.topic === 'string' ? req.body.topic.trim().slice(0, 240) : 'General Revision';
  const persona = typeof req.body?.persona === 'string' ? req.body.persona.trim().slice(0, 60) : 'Friendly Classmate';
  const extractedNotes = typeof req.body?.extractedNotes === 'string' ? req.body.extractedNotes : '';
  const spokenMode = Boolean(req.body?.spokenMode);
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode =
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined;

  if (!userMessage || userMessage.length > 4000) {
    res.status(400).json({ error: 'Message must be between 1 and 4000 characters.' });
    return;
  }

  const flagged = containsAbuse(userMessage);
  const safeUserMessage = flagged
    ? `I got frustrated. Please calmly help me refocus on ${topic}.`
    : userMessage;

  const sanitizedHistory = sanitizeHistory(req.body?.history);
  const historyBlock = sanitizedHistory
    .map((m) => `${m.role === 'assistant' ? 'Study Buddy' : 'Student'}: ${m.content}`)
    .join('\n');

  const promptInput = historyBlock
    ? `Recent conversation:\n${historyBlock}\n\nStudent: ${safeUserMessage}\nStudy Buddy:`
    : safeUserMessage;

  try {
    const interaction = await ai.interactions.create({
      model: TEXT_MODEL,
      store: false,
      generation_config: { thinking_level: 'minimal' },
      system_instruction: buildTutorSystemPrompt({
        topic,
        persona,
        language,
        detectedLanguageCode,
        extractedNotes,
        spokenMode,
      }),
      input: promptInput,
    });

    const reply = (interaction.output_text || '').trim();
    if (!reply) {
      res.status(502).json({ error: 'Tutor returned an empty response.' });
      return;
    }

    const locale =
      language === 'auto'
        ? detectLanguageFromText(reply, resolveLocaleCode(language, detectedLanguageCode))
        : resolveLocaleCode(language, detectedLanguageCode);

    res.json({
      reply,
      flagged,
      languageCode: locale,
      voice: resolveNativeVoice(language, locale),
    });
  } catch (err) {
    const status = err?.status || 500;
    res.status(status >= 400 && status < 600 ? status : 500).json({
      error: safeUpstreamError(status, 'Tutor chat request failed.'),
    });
  }
});

function initSse(res) {
  res.setHeader('Content-Type', 'text/event-stream; charset=utf-8');
  res.setHeader('Cache-Control', 'no-cache, no-transform');
  res.setHeader('Connection', 'keep-alive');
  res.setHeader('X-Accel-Buffering', 'no');
  res.flushHeaders();
}

function sendSse(res, event, data) {
  if (res.writableEnded || res.destroyed) return;
  res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
}

// 3b. Streaming Tutor Chat (SSE — streams text deltas immediately so TTS speaks sentence 1 while the rest generates)
app.post('/api/chat-stream', rateLimit(60), async (req, res) => {
  if (!ai) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const userMessage = typeof req.body?.userMessage === 'string' ? req.body.userMessage.trim() : '';
  const topic = typeof req.body?.topic === 'string' ? req.body.topic.trim().slice(0, 240) : 'General Revision';
  const persona = typeof req.body?.persona === 'string' ? req.body.persona.trim().slice(0, 60) : 'Friendly Classmate';
  const extractedNotes = typeof req.body?.extractedNotes === 'string' ? req.body.extractedNotes : '';
  const spokenMode = Boolean(req.body?.spokenMode);
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode =
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined;

  if (!userMessage || userMessage.length > 4000) {
    res.status(400).json({ error: 'Message must be between 1 and 4000 characters.' });
    return;
  }

  const flagged = containsAbuse(userMessage);
  const safeUserMessage = flagged
    ? `I got frustrated. Please calmly help me refocus on ${topic}.`
    : userMessage;

  const historyBlock = sanitizeHistory(req.body?.history)
    .map((m) => `${m.role === 'assistant' ? 'Study Buddy' : 'Student'}: ${m.content}`)
    .join('\n');

  const promptInput = historyBlock
    ? `Recent conversation:\n${historyBlock}\n\nStudent: ${safeUserMessage}\nStudy Buddy:`
    : safeUserMessage;

  initSse(res);
  let clientClosed = false;
  res.on('close', () => {
    if (!res.writableEnded) clientClosed = true;
  });

  try {
    const stream = await ai.interactions.create({
      model: TEXT_MODEL,
      store: false,
      stream: true,
      generation_config: { thinking_level: 'minimal' },
      system_instruction: buildTutorSystemPrompt({
        topic,
        persona,
        language,
        detectedLanguageCode,
        extractedNotes,
        spokenMode,
      }),
      input: promptInput,
    });

    let fullReply = '';
    for await (const event of stream) {
      if (clientClosed) break;
      if (event.event_type === 'step.delta' && event.delta.type === 'text' && event.delta.text) {
        fullReply += event.delta.text;
        sendSse(res, 'delta', { text: event.delta.text });
      }
    }

    if (!clientClosed) {
      const reply = fullReply.trim();
      const locale =
        language === 'auto'
          ? detectLanguageFromText(reply, resolveLocaleCode(language, detectedLanguageCode))
          : resolveLocaleCode(language, detectedLanguageCode);
      sendSse(res, 'done', {
        reply,
        flagged,
        languageCode: locale,
        voice: resolveNativeVoice(language, locale),
      });
      res.end();
    }
  } catch (err) {
    if (!clientClosed) {
      const status = err?.status || 500;
      sendSse(res, 'error', {
        error: safeUpstreamError(status, 'Tutor stream failed.'),
      });
      res.end();
    }
  }
});

// Pre-warms a gemini-4-live WebSocket while the student is speaking so replies start immediately
app.post('/api/live-warmup', rateLimit(120), (req, res) => {
  if (!liveAi) {
    res.status(503).json({ ok: false });
    return;
  }
  const sessionId = sanitizeSessionId(req.headers['x-session-id'] || req.body?.sessionId);
  const topic = typeof req.body?.topic === 'string' ? req.body.topic.trim().slice(0, 240) : 'General Revision';
  const persona = typeof req.body?.persona === 'string' ? req.body.persona.trim().slice(0, 60) : 'Friendly Classmate';
  const extractedNotes = typeof req.body?.extractedNotes === 'string' ? req.body.extractedNotes : '';
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode = resolveLocaleCode(
    language,
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined,
  );
  const history = sanitizeHistory(req.body?.history);

  void prewarmLiveSession({
    sessionId,
    topic,
    persona,
    language,
    detectedLanguageCode,
    extractedNotes,
    history,
  });

  res.json({ ok: true });
});

// 4. Native Speech-to-Speech Voice Turn (gemini-4-live — uses pre-warmed socket for sub-1.3s responses!)
app.post('/api/voice-turn', rateLimit(60), async (req, res) => {
  if (!liveAi) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const sessionId = sanitizeSessionId(req.headers['x-session-id'] || req.body?.sessionId);
  const audioBase64 = cleanBase64(req.body?.audioBase64);
  const mimeType =
    typeof req.body?.mimeType === 'string' && req.body.mimeType.trim()
      ? req.body.mimeType.trim().toLowerCase()
      : 'audio/wav';
  const topic = typeof req.body?.topic === 'string' ? req.body.topic.trim().slice(0, 240) : 'General Revision';
  const persona = typeof req.body?.persona === 'string' ? req.body.persona.trim().slice(0, 60) : 'Friendly Classmate';
  const extractedNotes = typeof req.body?.extractedNotes === 'string' ? req.body.extractedNotes : '';
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode =
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined;

  if (!audioBase64 || !ALLOWED_AUDIO_MIME_TYPES.has(mimeType)) {
    res.status(400).json({ error: 'Invalid or unsupported audio payload.' });
    return;
  }

  const wavBuffer = Buffer.from(audioBase64, 'base64');
  if (wavBuffer.byteLength === 0 || wavBuffer.byteLength > MAX_AUDIO_BYTES) {
    res.status(400).json({ error: 'Audio clip must be under 10 MB.' });
    return;
  }

  const pcmBuffer = extractPcmFromWav(wavBuffer, mimeType);
  if (pcmBuffer.byteLength < 640) {
    res.status(400).json({ error: 'Audio clip was too short.' });
    return;
  }

  const initialLocale = resolveLocaleCode(language, detectedLanguageCode);
  const voice = resolveNativeVoice(language, initialLocale);
  const sanitizedHistory = sanitizeHistory(req.body?.history);
  const configKey = buildConfigKey({
    language,
    locale: initialLocale,
    voice,
    topic,
    persona,
    extractedNotes,
  });

  const streamId = crypto.randomBytes(12).toString('hex');
  const entry = {
    id: streamId,
    createdAt: Date.now(),
    pcmChunks: [],
    subscribers: new Set(),
    done: false,
    error: null,
    transcript: '',
    reply: '',
    languageCode: initialLocale,
    voice,
    flagged: false,
  };
  voiceStreams.set(streamId, entry);
  setImmediate(pruneVoiceStreams);

  let responded = false;
  let claimedWarm = null;
  let freshSession = null;

  const replyWithStreamInfo = () => {
    if (responded || res.headersSent) return;
    responded = true;
    res.json({
      streamId,
      audioUrl: `/api/voice-stream/${streamId}.wav`,
      metaUrl: `/api/voice-meta/${streamId}`,
      languageCode: entry.languageCode,
      voice: entry.voice,
      transcript: entry.transcript.trim(),
      reply: entry.reply.trim(),
    });
  };

  const finalizeStream = (errMsg) => {
    if (entry.done) return;
    entry.done = true;
    if (errMsg) entry.error = errMsg;

    for (const sub of entry.subscribers) {
      if (!sub.writableEnded) sub.end();
    }
    entry.subscribers.clear();

    if (!responded && !res.headersSent) {
      if (errMsg && entry.pcmChunks.length === 0) {
        responded = true;
        res.status(502).json({ error: errMsg });
      } else {
        replyWithStreamInfo();
      }
    }

    const warmToClose = claimedWarm;
    claimedWarm = null;
    const freshToClose = freshSession;
    freshSession = null;

    setImmediate(() => {
      if (entry.transcript) {
        entry.flagged = containsAbuse(entry.transcript);
      }
      const detected =
        language === 'auto'
          ? detectLanguageFromText(`${entry.transcript} ${entry.reply}`, entry.languageCode)
          : initialLocale;
      entry.languageCode = detected;

      if (warmToClose) closeWarmSession(warmToClose);
      if (freshToClose) {
        try {
          freshToClose.close();
        } catch {}
      }

      if (!entry.error && entry.reply.trim()) {
        const nextHistory = [
          ...sanitizedHistory,
          ...(entry.transcript.trim() ? [{ role: 'user', content: entry.transcript.trim() }] : []),
          { role: 'assistant', content: entry.reply.trim() },
        ].slice(-MAX_HISTORY_MESSAGES);
        void prewarmLiveSession({
          sessionId,
          topic,
          persona,
          language,
          detectedLanguageCode: detected,
          extractedNotes,
          history: nextHistory,
        });
      }
    });
  };

  const timeout = setTimeout(() => {
    finalizeStream(entry.pcmChunks.length === 0 ? 'Voice response timed out.' : undefined);
  }, 18_000);

  const turnHandlers = {
    onMessage: (msg) => {
      const content = msg.serverContent;
      if (content?.inputTranscription?.text) {
        entry.transcript = `${entry.transcript} ${content.inputTranscription.text}`.trim();
      }
      if (content?.outputTranscription?.text) {
        entry.reply = `${entry.reply}${content.outputTranscription.text}`;
      }
      for (const part of content?.modelTurn?.parts ?? []) {
        if (part.inlineData?.data) {
          const pcmChunk = Buffer.from(part.inlineData.data, 'base64');
          entry.pcmChunks.push(pcmChunk);
          for (const sub of entry.subscribers) {
            if (!sub.writableEnded) sub.write(pcmChunk);
          }
          replyWithStreamInfo();
        }
      }
      if (content?.turnComplete) {
        clearTimeout(timeout);
        finalizeStream();
      }
    },
    onError: (err) => {
      clearTimeout(timeout);
      finalizeStream(err instanceof Error ? err.message : 'Gemini Live error.');
    },
    onClose: () => {
      clearTimeout(timeout);
      finalizeStream(entry.pcmChunks.length === 0 ? 'Voice stream closed early.' : undefined);
    },
  };

  try {
    let activeSession;
    const warm = warmSessions.get(sessionId);
    if (warm && !warm.dead && warm.configKey === configKey) {
      warmSessions.delete(sessionId);
      warm.handlers = turnHandlers;
      claimedWarm = warm;
      activeSession = warm.session;
    } else {
      if (warm) {
        warmSessions.delete(sessionId);
        closeWarmSession(warm);
      }
      const historyBlock = sanitizedHistory
        .map((m) => `${m.role === 'assistant' ? 'Study Buddy' : 'Student'}: ${m.content}`)
        .join('\n');
      const systemInstruction = `${buildTutorSystemPrompt({
        topic,
        persona,
        language,
        detectedLanguageCode: initialLocale,
        extractedNotes,
        spokenMode: true,
      })}${historyBlock ? `\n\nRECENT CHAT HISTORY:\n${historyBlock}` : ''}`;

      freshSession = await liveAi.live.connect({
        model: LIVE_MODEL,
        config: {
          responseModalities: [Modality.AUDIO],
          speechConfig: {
            voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
          },
          inputAudioTranscription: {},
          outputAudioTranscription: {},
          systemInstruction,
        },
        callbacks: {
          onmessage: turnHandlers.onMessage,
          onerror: turnHandlers.onError,
          onclose: turnHandlers.onClose,
        },
      });
      activeSession = freshSession;
    }

    const CHUNK_BYTES = 16000;
    for (let offset = 0; offset < pcmBuffer.length; offset += CHUNK_BYTES) {
      const slice = pcmBuffer.subarray(offset, Math.min(offset + CHUNK_BYTES, pcmBuffer.length));
      activeSession.sendRealtimeInput({
        audio: { data: slice.toString('base64'), mimeType: 'audio/pcm;rate=16000' },
      });
    }
    activeSession.sendRealtimeInput({ audioStreamEnd: true });
  } catch (err) {
    clearTimeout(timeout);
    const status = err?.status || 500;
    finalizeStream(safeUpstreamError(status, 'Failed to start live voice turn.'));
  }
});

// 4b. SSE Streaming Voice Turn (gemini-4-live — single SSE stream pushing audio URL, transcript, reply deltas, and done!)
app.post('/api/voice-turn-stream', rateLimit(60), async (req, res) => {
  if (!liveAi) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const sessionId = sanitizeSessionId(req.headers['x-session-id'] || req.body?.sessionId);
  const audioBase64 = cleanBase64(req.body?.audioBase64);
  const mimeType =
    typeof req.body?.mimeType === 'string' && req.body.mimeType.trim()
      ? req.body.mimeType.trim().toLowerCase()
      : 'audio/wav';
  const topic = typeof req.body?.topic === 'string' ? req.body.topic.trim().slice(0, 240) : 'General Revision';
  const persona = typeof req.body?.persona === 'string' ? req.body.persona.trim().slice(0, 60) : 'Friendly Classmate';
  const extractedNotes = typeof req.body?.extractedNotes === 'string' ? req.body.extractedNotes : '';
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode =
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined;

  if (!audioBase64 || !ALLOWED_AUDIO_MIME_TYPES.has(mimeType)) {
    res.status(400).json({ error: 'Invalid or unsupported audio payload.' });
    return;
  }

  const wavBuffer = Buffer.from(audioBase64, 'base64');
  if (wavBuffer.byteLength === 0 || wavBuffer.byteLength > MAX_AUDIO_BYTES) {
    res.status(400).json({ error: 'Audio clip must be under 10 MB.' });
    return;
  }

  const pcmBuffer = extractPcmFromWav(wavBuffer, mimeType);
  if (pcmBuffer.byteLength < 640) {
    res.status(400).json({ error: 'Audio clip was too short.' });
    return;
  }

  const initialLocale = resolveLocaleCode(language, detectedLanguageCode);
  const voice = resolveNativeVoice(language, initialLocale);
  const sanitizedHistory = sanitizeHistory(req.body?.history);
  const configKey = buildConfigKey({
    language,
    locale: initialLocale,
    voice,
    topic,
    persona,
    extractedNotes,
  });

  initSse(res);
  let clientClosed = false;
  res.on('close', () => {
    if (!res.writableEnded) clientClosed = true;
  });

  const streamId = crypto.randomBytes(12).toString('hex');
  const entry = {
    id: streamId,
    createdAt: Date.now(),
    pcmChunks: [],
    subscribers: new Set(),
    done: false,
    error: null,
    transcript: '',
    reply: '',
    languageCode: initialLocale,
    voice,
    flagged: false,
  };
  voiceStreams.set(streamId, entry);
  setImmediate(pruneVoiceStreams);

  let audioAnnounced = false;
  let claimedWarm = null;
  let freshSession = null;

  const finalizeStream = (errMsg) => {
    if (entry.done) return;
    entry.done = true;
    if (errMsg) entry.error = errMsg;

    for (const sub of entry.subscribers) {
      if (!sub.writableEnded) sub.end();
    }
    entry.subscribers.clear();

    const detected =
      language === 'auto'
        ? detectLanguageFromText(`${entry.transcript} ${entry.reply}`, entry.languageCode)
        : initialLocale;
    entry.languageCode = detected;

    const flagged = entry.transcript ? containsAbuse(entry.transcript) : false;
    entry.flagged = flagged;

    if (!clientClosed) {
      if (errMsg && entry.pcmChunks.length === 0) {
        sendSse(res, 'error', { error: errMsg });
      } else {
        sendSse(res, 'done', {
          streamId,
          transcript: entry.transcript.trim(),
          reply: entry.reply.trim(),
          languageCode: detected,
          voice: entry.voice,
          flagged,
        });
      }
      res.end();
    }

    const warmToClose = claimedWarm;
    claimedWarm = null;
    const freshToClose = freshSession;
    freshSession = null;

    setImmediate(() => {
      if (warmToClose) closeWarmSession(warmToClose);
      if (freshToClose) {
        try {
          freshToClose.close();
        } catch {}
      }
      if (!entry.error && entry.reply.trim()) {
        const nextHistory = [
          ...sanitizedHistory,
          ...(entry.transcript.trim() ? [{ role: 'user', content: entry.transcript.trim() }] : []),
          { role: 'assistant', content: entry.reply.trim() },
        ].slice(-MAX_HISTORY_MESSAGES);
        void prewarmLiveSession({
          sessionId,
          topic,
          persona,
          language,
          detectedLanguageCode: detected,
          extractedNotes,
          history: nextHistory,
        });
      }
    });
  };

  const timeout = setTimeout(() => {
    finalizeStream(entry.pcmChunks.length === 0 ? 'Voice response timed out.' : undefined);
  }, 18_000);

  const turnHandlers = {
    onMessage: (msg) => {
      const content = msg.serverContent;
      if (content?.inputTranscription?.text) {
        entry.transcript = `${entry.transcript} ${content.inputTranscription.text}`.trim();
        if (!clientClosed) sendSse(res, 'transcript', { text: entry.transcript });
      }
      if (content?.outputTranscription?.text) {
        entry.reply = `${entry.reply}${content.outputTranscription.text}`;
        if (!clientClosed) sendSse(res, 'delta', { text: content.outputTranscription.text });
      }
      for (const part of content?.modelTurn?.parts ?? []) {
        if (part.inlineData?.data) {
          const pcmChunk = Buffer.from(part.inlineData.data, 'base64');
          entry.pcmChunks.push(pcmChunk);
          for (const sub of entry.subscribers) {
            if (!sub.writableEnded) sub.write(pcmChunk);
          }
          if (!audioAnnounced) {
            audioAnnounced = true;
            if (!clientClosed) {
              sendSse(res, 'audio', {
                streamId,
                audioUrl: `/api/voice-stream/${streamId}.wav`,
                languageCode: entry.languageCode,
                voice: entry.voice,
              });
            }
          }
        }
      }
      if (content?.turnComplete) {
        clearTimeout(timeout);
        finalizeStream();
      }
    },
    onError: (err) => {
      clearTimeout(timeout);
      finalizeStream(err instanceof Error ? err.message : 'Gemini Live error.');
    },
    onClose: () => {
      clearTimeout(timeout);
      finalizeStream(entry.pcmChunks.length === 0 ? 'Voice stream closed early.' : undefined);
    },
  };

  try {
    let activeSession;
    const warm = warmSessions.get(sessionId);
    if (warm && !warm.dead && warm.configKey === configKey) {
      warmSessions.delete(sessionId);
      warm.handlers = turnHandlers;
      claimedWarm = warm;
      activeSession = warm.session;
    } else {
      if (warm) {
        warmSessions.delete(sessionId);
        closeWarmSession(warm);
      }
      const historyBlock = sanitizedHistory
        .map((m) => `${m.role === 'assistant' ? 'Study Buddy' : 'Student'}: ${m.content}`)
        .join('\n');
      const systemInstruction = `${buildTutorSystemPrompt({
        topic,
        persona,
        language,
        detectedLanguageCode: initialLocale,
        extractedNotes,
        spokenMode: true,
      })}${historyBlock ? `\n\nRECENT CHAT HISTORY:\n${historyBlock}` : ''}`;

      freshSession = await liveAi.live.connect({
        model: LIVE_MODEL,
        config: {
          responseModalities: [Modality.AUDIO],
          speechConfig: {
            voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
          },
          inputAudioTranscription: {},
          outputAudioTranscription: {},
          systemInstruction,
        },
        callbacks: {
          onmessage: turnHandlers.onMessage,
          onerror: turnHandlers.onError,
          onclose: turnHandlers.onClose,
        },
      });
      activeSession = freshSession;
    }

    const CHUNK_BYTES = 16000;
    for (let offset = 0; offset < pcmBuffer.length; offset += CHUNK_BYTES) {
      const slice = pcmBuffer.subarray(offset, Math.min(offset + CHUNK_BYTES, pcmBuffer.length));
      activeSession.sendRealtimeInput({
        audio: { data: slice.toString('base64'), mimeType: 'audio/pcm;rate=16000' },
      });
    }
    activeSession.sendRealtimeInput({ audioStreamEnd: true });
  } catch (err) {
    clearTimeout(timeout);
    const status = err?.status || 500;
    finalizeStream(safeUpstreamError(status, 'Failed to start live voice turn.'));
  }
});

app.get('/api/voice-stream/:id.wav', (req, res) => {
  const id = typeof req.params.id === 'string' ? req.params.id : '';
  const entry = voiceStreams.get(id);
  if (!entry) {
    res.status(404).end();
    return;
  }

  res.setHeader('Content-Type', 'audio/wav');
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('X-Content-Type-Options', 'nosniff');

  if (entry.done) {
    const pcm = Buffer.concat(entry.pcmChunks);
    const wav = Buffer.concat([buildWavHeader(pcm.length, 24000, false), pcm]);
    res.setHeader('Content-Length', String(wav.length));
    res.end(wav);
    return;
  }

  res.write(buildWavHeader(0, 24000, true));
  for (const chunk of entry.pcmChunks) {
    res.write(chunk);
  }
  entry.subscribers.add(res);
  res.on('close', () => {
    entry.subscribers.delete(res);
  });
});

app.get('/api/voice-meta/:id', (req, res) => {
  const id = typeof req.params.id === 'string' ? req.params.id : '';
  const entry = voiceStreams.get(id);
  if (!entry) {
    res.status(404).json({ error: 'Voice turn expired.' });
    return;
  }
  res.json({
    done: entry.done,
    error: entry.error,
    transcript: entry.transcript.trim(),
    reply: entry.reply.trim(),
    languageCode: entry.languageCode,
    voice: entry.voice,
    flagged: entry.flagged,
  });
});

// 5. Native Indian Voice Output for Text Chat & Starter Greetings
app.post('/api/tts', rateLimit(60), async (req, res) => {
  if (!liveAi) {
    res.status(503).json({ error: 'GEMINI_API_KEY is not configured on the server.' });
    return;
  }

  const text = typeof req.body?.text === 'string' ? req.body.text.trim() : '';
  const language = normalizeLanguage(req.body?.language);
  const detectedLanguageCode =
    typeof req.body?.detectedLanguageCode === 'string'
      ? req.body.detectedLanguageCode.trim()
      : undefined;

  if (!text) {
    res.status(400).json({ error: 'Text is required for speech synthesis.' });
    return;
  }

  const cleanedText = cleanTextForSpeech(text).slice(0, 2400);
  if (!cleanedText) {
    res.status(400).json({ error: 'Text is required for speech synthesis.' });
    return;
  }

  const detectedLocale =
    language === 'auto'
      ? detectLanguageFromText(cleanedText, resolveLocaleCode(language, detectedLanguageCode))
      : resolveLocaleCode(language, detectedLanguageCode);
  const voice = resolveNativeVoice(language, detectedLocale);
  const langLabel =
    language === 'hinglish'
      ? 'Hinglish'
      : LANGUAGE_LABELS[detectedLocale] || 'Indian English';

  try {
    let wavBuffer;
    try {
      wavBuffer = await synthesizeViaLive({
        text: cleanedText,
        voice,
        languageLabel: langLabel,
      });
    } catch {
      const interaction = await liveAi.interactions.create({
        model: TTS_FALLBACK_MODEL,
        store: false,
        input: [
          {
            type: 'text',
            text: cleanedText,
            annotations: [
              {
                type: 'speech_metadata',
                style: 'Warm, upbeat, friendly Indian study buddy having a casual, brisk conversation',
              },
            ],
          },
        ],
        response_format: { type: 'audio' },
        generation_config: {
          speech_config: [
            {
              language: detectedLocale,
              voice,
            },
          ],
        },
      });
      const audioData = interaction.output_audio?.data;
      if (!audioData) {
        throw new Error('No audio returned by fallback TTS.');
      }
      wavBuffer = Buffer.from(audioData, 'base64');
    }

    res.json({
      audioBase64: wavBuffer.toString('base64'),
      mimeType: 'audio/wav',
      languageCode: detectedLocale,
      voice,
    });
  } catch (err) {
    const status = err?.status || 500;
    res.status(status >= 400 && status < 600 ? status : 500).json({
      error: safeUpstreamError(status, 'Gemini voice synthesis failed.'),
    });
  }
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`Study Buddy backend running on http://localhost:${PORT} (Gemini Live native voices)`);
});
