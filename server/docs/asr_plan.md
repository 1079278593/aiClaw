# 语音识别（ASR）接入方案

本文说明把 NAS 上的 SenseVoice / FunASR 服务接进 aiClaw 的方案，
包括**已实测的服务能力**、**已在 NAS 上做的配置改动**、**服务端已实现的部分**，
以及**待做的移动端接入**。

> **状态**：
> - 服务端（配置 / 转写模块 / HTTP 路由 / 测试）**已实现并通过端到端验证**，见第 4 节。
> - 移动端（长按录音、占位气泡、动效、失败重试）**已实现**，见第 5 节。
> - 上游服务的 VAD 已关闭，静音防护改由 aiclaw 自己做，见 3.3 与 4.2。

结论先行：服务可直接接入，改动集中在新增一个 `asr` 配置段、一个转写服务模块、一个 HTTP 路由，
以及移动端录音结束后的一次接口调用。不需要引入新依赖。

---

## 1. 服务现状（实测）

| 项 | 值 |
| --- | --- |
| 地址 | `http://192.168.0.104:9991` |
| 容器 | `sensevoice-asr`，镜像 `falconia/sense-voice-openai-api:latest` |
| compose 目录 | `/volume1/docker/funasr/docker-compose.yaml` |
| 模型目录（挂载） | `/volume1/docker/funasr/models` → `/app/models` |
| 模型 | `iic/SenseVoiceSmall`（约 3 亿参数，CPU） |
| 交互方式 | OpenAI 兼容 REST |

### 1.1 接口

```
POST /v1/audio/transcriptions
Content-Type: multipart/form-data
  file = <音频文件>

200 → {"text": "识别结果"}
```

只有 `file` 一个参数，**没有** `language` / `model` / `use_itn` 等可传字段。
`use_itn`、`VAD_ENABLE` 之类都是**容器启动时的环境变量**，query 传参实测无效。

辅助端点：

- `GET /` 返回服务信息
- `GET /health` 返回模型、VAD、ITN 的运行状态（用于 aiclaw 侧做可用性探测）

### 1.2 支持的音频格式

按容器返回的错误信息，白名单为：
`.flac .m4a .mp3 .mp4 .mpeg .mpga .ogg .opus .wav .webm`

**移动端现在录的 `AudioEncoder.aacLc` 64kbps 单声道 m4a 可直接上传，无需转码。**

### 1.3 错误行为

| 情况 | 状态码 | 返回 |
| --- | --- | --- |
| 非白名单后缀 | 400 | `detail.error.code = unsupported_file_format` |
| 缺少 `file` 字段 | 422 | FastAPI 校验错误数组 |
| 上传上限 | — | `MAX_FILE_SIZE` 默认 25MB |

---

## 2. 已在 NAS 上完成的配置改动

接入前实测发现两个必须修的问题，都已通过 compose 环境变量解决，**不需要改镜像**。
但两个模型都需要单独下载——已固化成 compose 里的 `model-init` 服务，见 2.1。

### 2.1 完整的 compose 文件

**仓库里的正本**：`deploy/funasr/docker-compose.yaml`。
NAS 上的 `/volume1/docker/funasr/docker-compose.yaml` 由它同步过去，两边应保持一致。

```yaml
services:
  # 首次启动前把模型下载到挂载卷。
  # 镜像里不带任何模型（/app/models 会被挂载覆盖），所以这一步不能省。
  # 模型已存在时 snapshot_download 会直接复用缓存，不重下。
  model-init:
    image: falconia/sense-voice-openai-api:latest
    container_name: sensevoice-model-init
    entrypoint: ["python", "-c"]
    command:
      - |
        from modelscope import snapshot_download
        for repo in (
            "iic/SenseVoiceSmall",
            "iic/speech_fsmn_vad_zh-cn-16k-common-pytorch",
        ):
            print(f"==> {repo}")
            print(snapshot_download(repo, cache_dir="/app/models"))
    volumes:
      - /volume1/docker/funasr/models:/app/models   # 与 asr 服务共用同一个模型目录
    restart: "no"

  asr:
    image: falconia/sense-voice-openai-api:latest
    container_name: sensevoice-asr
    restart: unless-stopped
    ports:
      - "9991:9991"
    volumes:
      - /volume1/docker/funasr/models:/app/models
    environment:
      - MODEL_BASE_PATH=/app/models
      - MODEL_PATH=/app/models/iic/SenseVoiceSmall
      - DEVICE_TYPE=cpu
      - CPU_NUM=4
      - USE_ITN=true       # 输出标点并把「七天」规范成「7天」
      - VAD_ENABLE=true    # 切掉静音，避免静音识别出「我」
    depends_on:
      model-init:
        condition: service_completed_successfully
```

两个关键点：

1. **`model-init` 是一次性任务容器**，跑完就跑到 `Exited (0)`，不要以为它挂了。它的唯一职责是把模型落到挂载卷。
2. **`depends_on` 用的是 `service_completed_successfully`**，也就是必须等下载**成功退出**才启动 `asr`。这样首次部署不用手工等待、也不会出现 asr 抢在模型前启动而崩溃重启。

### 2.2 为什么模型必须单独下载

实测确认：**这个镜像里不带任何模型**。挂载 `/app/models` 会把镜像内该目录整个覆盖，
而镜像里连 `iic/` 目录都没有。所以无论是 SenseVoiceSmall 还是 VAD 模型，都必须由外部提供。

早先的说法「镜像自带 SenseVoiceSmall、只缺 VAD」是错的——那是当时挂载卷里已经有前人下好的文件造成的假象。
**从零复刻时，两个模型都要下**。这也是把下载固化成 `model-init` 的原因。

模型体积很小，不必担心下载成本：

| 模型 | 体积 |
| --- | --- |
| `iic/SenseVoiceSmall` | 约 900MB（含示例音频） |
| `iic/speech_fsmn_vad_zh-cn-16k-common-pytorch` | 3.9MB |

`snapshot_download` 是幂等的：模型已存在时只做本地校验，实测 1.1 秒返回，不会重新下载。
所以每次 `docker compose up -d` 都会跑一遍 `model-init` 是安全的、代价可忽略。

### 2.3 旧版本升级（本文成文时已完成）

如果某台机器上还是旧的两服务 compose（没有 `model-init`），有两种做法：

**A. 直接用新文件覆盖（推荐）**

```bash
# 本机
scp deploy/funasr/docker-compose.yaml ming@192.168.0.104:/volume1/docker/funasr/docker-compose.yaml
# NAS 上
cd /volume1/docker/funasr && docker compose up -d --force-recreate
```

**B. 只补模型、sync compose**

```bash
docker exec sensevoice-asr python -c "
from modelscope import snapshot_download
print(snapshot_download('iic/speech_fsmn_vad_zh-cn-16k-common-pytorch', cache_dir='/app/models'))
"
```

然后照 A 覆盖 compose。**建议一定用 A**，让 NAS 文件和仓库正本保持一致，否则下次复刻又要想「当时手敲了哪几行」。

### 2.3 生效后的 `/health`

```json
{
  "status": "UP",
  "components": {
    "model":  { "status": "UP", "details": { "path": "/app/models/iic/SenseVoiceSmall", "device": "cpu" } },
    "vad":    { "status": "UP", "details": { "enabled": true, "path": "/app/models/iic/speech_fsmn_vad_zh-cn-16k-common-pytorch" } },
    "service":{ "status": "UP", "details": { "batch_size": 64, "use_itn": true } }
  }
}
```

`vad.enabled` 与 `service.use_itn` 都应显示为 `true`。若 `vad.status` 是
`NOT_CONFIGURED` 或启动失败，说明模型没落对位置，服务会因加载 VAD 失败而起不来。

### 2.4 从零复刻（新机器 / 清空模型目录）

只有三步，**不需要手动 `docker exec` 下模型**——那是 `model-init` 的活：

```bash
# 1. NAS 上建目录
mkdir -p /volume1/docker/funasr/models

# 2. 把仓库里的 compose 放过去
scp deploy/funasr/docker-compose.yaml ming@192.168.0.104:/volume1/docker/funasr/

# 3. 启动（首次会自动下载两个模型，约 1~3 分钟）
#    NAS 上执行：
cd /volume1/docker/funasr && docker compose up -d
```

启动过程的预期输出：

```
Container sensevoice-model-init Creating
Container sensevoice-asr      Creating
Container sensevoice-model-init Started
Container sensevoice-model-init Waiting     ← asr 在等模型下载
Container sensevoice-model-init Exited      ← 下载完成，退出码 0
Container sensevoice-asr      Started
```

然后验收：

```bash
curl -s http://192.168.0.104:9991/health
```

`model.status` 与 `vad.status` 都应为 `UP`，`vad.enabled` 与 `use_itn` 都应为 `true`。

**如果 `model-init` 一直卡在 Running**：看它的日志，通常是从 modelscope 拉模型慢，
或 NAS 出网受限。用 `docker logs sensevoice-model-init` 查看进度，多个模型下载加起来可能要几分钟。

**如果 asr 没起来且日志报模型找不到**：说明 `model-init` 没成功。先看
`docker logs sensevoice-model-init`，再确认 `/volume1/docker/funasr/models/iic/`
下确实有 `SenseVoiceSmall` 和 `speech_fsmn_vad_zh-cn-16k-common-pytorch` 两个目录。

**换了模型存储位置**：compose 里两处 `volumes` 都要改（`model-init` 和 `asr` 各一处），
两处必须指向同一个宿主机路径，否则会「下到 A、用 B」。

**NAS 不能出网时**：先在任意能出网的机器上下载好这两个模型目录，
拷进 `/volume1/docker/funasr/models/iic/`，然后注释掉 `asr` 的 `depends_on`
（因为 `model-init` 会失败并卡住启动）。

---

## 3. 实测结论

### 3.1 效果

| 场景 | 规格 | 结果 |
| --- | --- | --- |
| 普通话短句 | 16k WAV | ✅ 完全正确 |
| App 实际录制格式 | m4a AAC 64k 单声道 | ✅ 完全正确 |
| 30 秒多句长音频 | m4a | ✅ 标点齐全，数字转阿拉伯数字 |
| 白噪声干扰（约 -26dB） | 16k WAV | ✅ 完全正确 |
| 首尾各 2 秒静音 | 16k WAV | ✅ 自动截掉静音 |
| 纯静音 3 秒 | 16k WAV | ✅ 返回空字符串 |
| 纯英文 | m4a | ✅ 完全正确 |
| 中英混合 | m4a | ⚠️ 专有名词可能拼错（`Flutter` → `fluter`） |

### 3.2 开启 ITN 前后的差异

关时：

```
第一件事情是关于知识库的结构调整我们计划把心得和人物档案拆成两个独立的存储区各自有独立的索引文件……
```

开时：

```
第一件事情是关于知识库的结构调整。我们计划把心得和人物档案拆成两个独立的存储区，各自有独立的索引文件。……
```

同时 `七天` 会规范化成 `7天`。**这个开关必须开**，否则写入心得的正文是一整段没有断句的文字。

### 3.3 VAD：必须关掉，静音防护改由 aiclaw 做

**结论与前期的判断相反，这里记录实测修正。**

VAD 开启时，服务会按停顿切段、逐段识别再拼接。**段边界会把词切断**，
而且是稳定复现、不是偶发：

| 版本 | 46 秒音频的结果 |
| --- | --- |
| 开 VAD | `第四是文档结。够目录和知识库…` ❌ |
| 关 VAD | `第四是文档结构，目录和知识库…` ✅ |

不是标点差异，是**字错了**（“结构”被切成“结”+“够”）。这直接违背“要看到完整内容”，
所以 `VAD_ENABLE=false`。

关掉之后，**整段静音会返回 `我。`**（幻觉）。这个坑改由 aiclaw 在本地挡掉：

- **PCM WAV**：看前 200ms 的采样峰值，低于满量程 1% 视为静音。
  WAV 不压缩，静音也有 32KB/s，按码率判断无效。
- **压缩音频（m4a/mp3…）**：看平均码率。实测 3 秒静音 m4a 是 402 B/s，
  真实语音 4238~9134 B/s，阈值取 1200 B/s。

实测效果：整段静音在 aiclaw 侧 6ms 返回 `{"text":"","skipped":"silent"}`，不打上游。

> 阈值不能取高：64kbps 是**峰值**码率，46 秒正常说话平均只有 4.2 KB/s。
> 取 6KB/s 会把正常长录音全部误判成静音。

**另一条被否掉的方案**：客户端把长音频切成固定小块分别识别再拼接——不行。
实测 10 秒切块时，“文档结构”被切成“文档结”+“狗目录”，比 VAD 更糟。
整段上传即可，服务端能处理任意时长。

### 3.4 性能

| 项 | 耗时 |
| --- | --- |
| 1 秒音频 | 0.72 ~ 0.75s |
| 30 秒音频 | 3.3 ~ 3.4s |
| 开启 VAD 前 30 秒音频 | 4.5s |

开启 VAD 后**反而更快**，因为静音段在识别前就被切掉了。

### 3.5 并发

实测 5 路并发是**串行排队**的：耗时依次约 0.78、1.52、2.06、2.66、3.27 秒，
每路加约 0.5 秒。服务为单 worker。

个人使用无影响，且**不会报错、只是排队**，所以 aiclaw 侧不需要做并发限流。
若将来多设备同时录音，给容器加 worker 参数即可。

### 3.6 已知缺陷

VAD 按停顿切段后会逐段识别、再拼接文本，偶尔会在**段边界切断一个词**。
实测一句较长的合成语音里出现过：

```
……每天做一次。量备份保留最近7天。     ← 原文「增量备份」，被切成「一次。」+「量备份」
```

这是该镜像固定 `vad_kwargs={"max_single_segment_time": 30000}` 且未开启
`merge_vad` 造成的。**不是偶发**——46 秒音频每次都错。

处理方式：**关 VAD**（见 3.3），静音防护改由 aiclaw 做。
这比自建镜像简单得多，也不用维护。

---

## 4. 服务端实现（已完成）

### 4.1 配置

`server/src/config/schema.ts` 新增 `AsrConfigSchema`：

```ts
export const AsrConfigSchema = z.object({
  enabled: z.boolean().default(false),
  baseUrl: z.string().default(""),        // 例：http://192.168.0.104:9991
  timeoutMs: z.number().int().min(1000).max(300_000).default(60_000),
  minAudioMs: z.number().int().min(0).max(10_000).default(300),
  minTextLength: z.number().int().min(0).max(100).default(1),
  retryTtlMs: z.number().int().min(0).max(3_600_000).default(600_000),
});
```

默认 `enabled: false`，**不配就不走新链路**，已有部署零影响。
`server/templates/config.json` 已同步。

两处容易踩的坑，改配置时务必注意：

1. **`asr` 在 `ConfigSchema` 里是 `optional()`**，不能设 `.default()`。
   `Config` 类型被大量测试和脚本用字面量构造，强制必填会逼所有构造点加字段。
   运行时由 `getAsrConfig()` 补默认值。
2. **`mergeWithDefaults()`（`config/index.ts`）是逐字段白名单合并**，
   新配置段必须显式加进去，否则会被 zod 静默剥掉——表现为
   “config.json 里明明写了 `asr.enabled=true`，接口却返回 `enabled:false`”。
   这个坑排查了很久，改动配置结构时优先怀疑这里。

`baseUrl` 不做硬编码：aiclaw 与 FunASR 虽同在 NAS，但一个是容器内 IP、
另一个走宿主端口映射，写死会在换网段时失效。

### 4.2 转写模块 `src/asr/`

| 文件 | 职责 |
| --- | --- |
| `audio-meta.ts` | 估时长：WAV 读 `data` chunk，mp4 读 `mvhd` 的 duration/timescale |
| `index.ts` | 主流程 + 静音判定（WAV 看采样峰值，压缩格式看码率） |
| `tmp.ts` | 临时音频暂存，成功即删、失败按 TTL 保留供重试 |

主流程顺序（`transcribe()`）：

1. 未启用 / 没填 `baseUrl` → 返回 `disabled` / `unconfigured`
2. 后缀不在白名单 → `unsupported_format`
3. 时长 < `minAudioMs` → `{ text: "", skipped: "too_short" }`，不发请求
4. 判定整段静音 → `{ text: "", skipped: "silent" }`，不发请求
5. `fetch` + `FormData` + `Blob` 上传，`AbortSignal.timeout(timeoutMs)`
6. 结果去空白，短于 `minTextLength` → `skipped: "silent"`

不新增依赖，全用 Node 内置能力。

### 4.3 路由

```
GET  /api/asr/status              → { enabled, ready, minAudioMs }
POST /api/asr/transcribe          multipart: file
                                  → 200 { text, skipped }
                                  → 409 { error: "asr_disabled" }
                                  → 502 { error, code, clipId }   失败，音频已留着
POST /api/asr/transcribe/:clipId  重试
                                  → 200 { text, skipped }
                                  → 410 { error, code: "clip_gone" } 已过期
```

**成功即删临时音频；失败保留 `retryTtlMs`（默认 10 分钟）并返回 `clipId`。**
用户不用重说一遍，点重试就行。

`GET /api/asr/status` 供客户端决定语音按钮是否可点，**不返回 `baseUrl`**
（地址只在服务端，App 不感知）。

### 4.4 实测验收

真实 FunASR 服务的端到端结果：

| 场景 | 结果 | 耗时 |
| --- | --- | --- |
| 短语音 3.9s | `请帮我把明天上午的会议改到下午2点。` | 0.57s |
| 长语音 46s | 完整无切词（“文档结构”正确） | 4.8s |
| 整段静音 WAV | `{"text":"","skipped":"silent"}` | 6ms（未打上游） |
| 不支持格式 | `不支持的音频格式：.txt` | — |

测试：`src/asr/*.test.ts` + `src/server/routes/asr.test.ts`，共 35 个用例，
覆盖未启用/静音/误触/超时/上游报错/重试/路径穿越等分支。全量 677 个测试通过。

---

## 5. 移动端实现（已完成）

### 5.1 交互形态：长按输入框

参考微信「按住转文字」与豆包「发消息或按住说话…」的做法，
**不新增麦克风按钮**，而是复用一个输入框两种手势：

- **轻点** → 弹键盘打字
- **长按**（输入框为空时）→ 开始录音，松手结束并发送

判断依据是 `_input.text.isEmpty`：**输入框有文字时保持原生选词**，不触发录音。
这样打字和说话互不干扰。

配套的全屏浮层（必需，否则用户不知道松手会发生什么）：

```
松开 发送
上滑 取消
```

另加两条防误触规则：

- 按住 < 300ms 视为误触，不录音
- 上滑超过屏高 12% = 取消，不发送

### 5.2 代码落点

| 文件 | 职责 |
| --- | --- |
| `lib/src/asr_client.dart` | `/api/asr/*` 客户端，解析 `clipId` / `silent` / `expired` |
| `lib/ui/voice_input.dart` | `VoiceRecorder`（录音会话）、`VoiceHoldOverlay`、`TypingDots`、`TranscribeFailure` |
| `lib/src/app_controller.dart` | `beginVoiceMessage` / `retryVoiceMessage` / `discardVoiceMessage` |
| `lib/src/chat_models.dart` | `DisplayMessage.transcribing` / `transcribeError` / `transcribeClipId` |

`ApiClient` 新增了 `postMultipartAllowError` 和 `getJsonAllowError`：
识别失败时服务端在**同一响应**里给出 `clipId`，用原来的 `postMultipart`
会抛异常把它丢掉，用户就只能重说一遍。

### 5.3 三个页面的差异

| | 聊天页 / 咨询页 | 人物页原文 | 心得页 |
| --- | --- | --- | --- |
| 触发 | 长按空输入框 | 点麦克风按钮 | 点录音按钮 |
| 识别后 | 发消息给 AI | 直接存一条记录 | 作为 `transcript` 随音频上传 |
| 占位 | 气泡「正在识别 ●●●」 | 输入框下方 | 正文下方「正在识别这段录音」 |
| 失败 | 气泡内「重试 / 放弃」 | 输入框下方「重试 / 放弃」 | 提示一次，**音频照常保存** |

聊天页的占位是**真的消息气泡**（`DisplayMessage.transcribing`），不是页面级 loading：
识别完成时它是原地换文字再发送，所以不会出现「转完才蹦出一条消息」的跳变。
`sendChat` 为此拆出了 `_dispatchChat`，语音路径复用它发**同一条气泡**。

**人物页与心得页都不再跑系统识别**（`speech_to_text` 的调用已全部移除）：

- 人物页原话记录要的是「字对」，系统识别对专有名词明显更差
- 心得页的录音通常很长，边录边转的错字用户未必会改

> `speech_to_text` 依赖仍留在 `pubspec.yaml`：删依赖会让 lockfile 与
> 现有安装产生无谓 diff，而且系统识别是唯一可用的退路。留着的代价只是包体积。

### 5.4 保留的能力（明确没删）

- 录音文件仍照常保存为附件（`:::aiclaw-audio[...]` 标记不变），
  转写文本只是它的 `transcript` 字段
- 心得页识别失败**不阻塞音频上传**：录音有保存价值，字可以以后再补
- 空文本 / 静音 / 过短音频静默丢弃，不弹错
- 原有草稿、附图、附带文档、`@` `/` 补全等逻辑不变

---

## 6. 实施状态

1. ~~服务端配置~~（已完成）
2. ~~服务端模块与路由~~（已完成，含测试）
3. ~~移动端录音组件~~（已完成：长按手势 + 全屏浮层 + 上滑取消）
4. ~~聊天页接入~~（已完成：占位气泡 + 三点动效 + 失败重试）
5. ~~人物页改造~~（已完成：删系统识别、接 FunASR、识别后自动存一条）
6. ~~心得页改造~~（已完成：去掉实时系统识别，改录完再转，失败不挡音频保存）
7. ~~验证~~（已完成：`flutter analyze` 无 error、`flutter test` 204 通过、
   `flutter build ios --no-codesign` 通过；服务端 680 通过）

真机效果待用户安装确认。

### 6.1 上线后遇到的两个问题（已修）

**`asr_disabled`**：NAS 上 `tenants/*/config.json` 里根本没有 `asr` 段。
配置是**每个请求热加载**（`http.ts` 里 `loadConfigWithoutApiKey`），
所以补上 `asr` 段后无需重启容器；但段缺失时 `enabled` 退回默认 `false`，
接口直接 409。

排查顺序（本次就是这样定位的）：

```bash
curl -s http://192.168.0.104:9991/health          # 上游活没活
docker exec aiclaw-aiclaw-1 node -e \             # 容器到上游通不通
  'http.get("http://192.168.0.104:9991/health",r=>console.log(r.statusCode))'
# 然后看租户配置里到底有没有 asr 段
```

当时三项里前两项都正常，问题只在配置缺失。
**客户端也不该把 `asr_disabled` 原样显示给用户**——现已翻成
「服务端未开启语音识别（config.json 的 asr.enabled 为 false）」。

**一直停在「正在识别」**：根因是 `ApiClient` 没有任何超时，
而且 `_runVoiceMessage` 只 `catch (ApiException)`。请求挂住或抛别的异常时，
占位气泡就永远转着三个点。现在：

- `ApiClient` 所有请求都有超时（普通 30s、上传 90s），超时抛 `ApiException`
- 三个页面的识别路径都补了兜底 `catch`，任何异常都会落成一条失败提示
- 占位气泡建不起来（如 WS 断开）时会弹一句「未连接服务器，语音未发送」

**单字幻觉**：VAD 关闭后上游对非人声会编出「我。」。实测 1.5s 纯 440Hz
正弦就能复现，而且码率判据抓不到（它确实是有效音频）。现在
`isLikelyHallucination` 把「长度 1 且去掉标点只剩一个字」的结果按静音丢弃；
真实录音验证过不受影响（「呃，这是个测试的说话…」正常返回）。

---

## 7. 待确认

- 真实录音（非 TTS 合成）的中英混合与专有名词表现，建议用真机录几段技术讨论再评；
- 人物页采用「识别后自动提交」：这是记录页，多一步确认反而更慢。
  如果实际用起来觉得太急，改成「填进输入框等用户点发送」只需去掉 `_send()` 调用。
