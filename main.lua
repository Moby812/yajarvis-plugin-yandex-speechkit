-- Yandex SpeechKit — плагин STT/TTS для YaJarvis.
--
-- provides: ["stt", "tts"]
--   transcribe(req)  -> STT : Yandex SpeechKit (синхронный stt:recognize), движок Алисы
--   speak(req)       -> TTS : Yandex SpeechKit (tts:synthesize), голос Алисы (alena)
--
-- Ограничение: из Lua доступен только HTTP (jarvis.fetch), gRPC-стриминг SpeechKit недоступен,
-- поэтому STT/TTS используют синхронные REST-эндпоинты. Это нормально для коротких реплик.

local YANDEX_STT     = "https://stt.api.cloud.yandex.net/speech/v1/stt:recognize"
local YANDEX_TTS     = "https://tts.api.cloud.yandex.net/speech/v1/tts:synthesize"

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- ============================================================
-- base64 утилиты
-- ============================================================

local function base64_encode(raw)
  local k = (3 - (#raw % 3)) % 3
  local s = raw .. string.rep("\0", k)
  local out = {}
  for i = 1, #s, 3 do
    local a = string.byte(s, i)
    local c = string.byte(s, i + 1)
    local d = string.byte(s, i + 2)
    local n = (a << 16) + (c << 8) + d
    out[#out + 1] = string.sub(B64, (n >> 18) + 1, (n >> 18) + 1)
    out[#out + 1] = string.sub(B64, ((n >> 12) & 63) + 1, ((n >> 12) & 63) + 1)
    out[#out + 1] = string.sub(B64, ((n >> 6) & 63) + 1, ((n >> 6) & 63) + 1)
    out[#out + 1] = string.sub(B64, (n & 63) + 1, (n & 63) + 1)
  end
  if k == 1 then out[#out] = "=="
  elseif k == 2 then out[#out] = "=" end
  return table.concat(out)
end

local function base64_decode(s)
  s = string.gsub(s, "[^" .. B64 .. "=]", "")
  local n = #s
  local out = {}
  local buf, bits = 0, 0
  for i = 1, n do
    local c = string.sub(s, i, i)
    if c ~= "=" then
      local v = (string.find(B64, c, 1, true) or 0) - 1
      buf = buf * 64 + v
      bits = bits + 6
      if bits >= 8 then
        bits = bits - 8
        out[#out + 1] = string.char((buf >> bits) & 0xff)
      end
    end
  end
  return table.concat(out)
end

-- Убираем WAV-заголовок (RIFF), возвращаем сырые PCM-байты.
local function wav_to_pcm(wav)
  local data_pos = string.find(wav, "data", 1, true)
  if data_pos then
    return string.sub(wav, data_pos + 8)
  end
  if #wav > 44 then
    return string.sub(wav, 45)
  end
  return wav
end

-- ============================================================
-- Yandex SpeechKit: STT (распознавание)
-- ============================================================

local function speechkit_stt(request)
  local key = jarvis.settings.speechkit_api_key or ""
  local folder = jarvis.settings.speechkit_folder_id or ""
  if key == "" or folder == "" then
    error("Укажите SpeechKit API-ключ и Folder ID в настройках плагина")
  end

  local lang = "ru-RU"

  local wav = base64_decode(request.audio_b64 or "")
  if #wav == 0 then
    error("SpeechKit STT: пустое аудио")
  end
  local pcm = wav_to_pcm(wav)

  local url = YANDEX_STT
    .. "?lang=" .. jarvis.urlencode(lang)
    .. "&folderId=" .. jarvis.urlencode(folder)
    .. "&format=lpcm"
    .. "&sampleRateHertz=16000"

  local resp = jarvis.fetch(url, {
    method = "POST",
    headers = {
      ["Authorization"] = "Api-Key " .. key,
      ["Content-Type"] = "audio/x-pcm;bit=16;rate=16000",
    },
    body_base64 = base64_encode(pcm),
  })

  if not resp.ok then
    error("SpeechKit STT HTTP " .. tostring(resp.status) .. ": " .. string.sub(resp.body or "", 1, 200))
  end

  local data = jarvis.json.decode(resp.body)
  if type(data.error_message) == "string" and data.error_message ~= "" then
    error("SpeechKit STT: " .. data.error_message)
  end
  return { text = data.result or "" }
end

-- ============================================================
-- Yandex SpeechKit: TTS (синтез, голос Алисы)
-- ============================================================

local function speechkit_tts(request)
  local key = jarvis.settings.speechkit_api_key or ""
  local folder = jarvis.settings.speechkit_folder_id or ""
  if key == "" or folder == "" then
    error("Укажите SpeechKit API-ключ и Folder ID в настройках плагина")
  end

  local text = request.text or ""
  if text == "" then
    error("SpeechKit TTS: пустой текст")
  end

  local voice = request.voice
  if not voice or voice == "" then
    voice = jarvis.settings.speechkit_voice or "alena"
  end
  local emotion = jarvis.settings.speechkit_emotion or "neutral"

  -- Доступность эмоций зависит от голоса. По документации SpeechKit good/evil
  -- поддерживают только «премиальные» голоса (filipp, jane, omazh, zahar, ermil),
  -- у остальных (в т.ч. alena) доступна только neutral.
  local EMOTION_VOICES = { filipp = true, jane = true, omazh = true, zahar = true, ermil = true }
  local effective_voice = (voice ~= "") and voice or "alena"
  if emotion ~= "neutral" and not EMOTION_VOICES[effective_voice] then
    -- Несовместимую эмоцию сбрасываем на нейтральную, чтобы не ловить ошибку API.
    emotion = "neutral"
  end
  voice = effective_voice

  local url = YANDEX_TTS
    .. "?text=" .. jarvis.urlencode(text)
    .. "&lang=ru-RU"
    .. "&folderId=" .. jarvis.urlencode(folder)
    .. "&voice=" .. jarvis.urlencode(voice)
    .. "&emotion=" .. jarvis.urlencode(emotion)
    .. "&format=lpcm"
    .. "&sampleRateHertz=48000"

  local resp = jarvis.fetch(url, {
    method = "POST",
    headers = { ["Authorization"] = "Api-Key " .. key },
    response_encoding = "base64",
  })

  if not resp.ok then
    error("SpeechKit TTS HTTP " .. tostring(resp.status) .. ": " .. string.sub(resp.body or "", 1, 200))
  end

  local audio_b64 = resp.body_base64 or ""
  if audio_b64 == "" then
    error("SpeechKit TTS: пустой ответ")
  end

  return { audio = audio_b64, rate = 48000 }
end

-- ============================================================
-- Экспорт для YaJarvis
-- ============================================================

return {
  init = function()
    local sk_ok = (jarvis.settings.speechkit_api_key or "") ~= "" and (jarvis.settings.speechkit_folder_id or "") ~= ""
    jarvis.status(sk_ok and "Готов" or "Заполните ключи SpeechKit")
  end,

  configure = function(settings)
    local sk_ok = (settings.speechkit_api_key or "") ~= "" and (settings.speechkit_folder_id or "") ~= ""
    jarvis.status(sk_ok and "Готов" or "Заполните ключи SpeechKit")
  end,

  transcribe = speechkit_stt,
  speak = speechkit_tts,
}