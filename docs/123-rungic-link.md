# Rungic Link：电脑配对与连接协议（v1）

## 范围与来源

2026-12-20，用户要求做一个电脑端常驻工具（先 macOS，以后 Windows、Linux）：和 Rungic 手机配对后，在电脑上收发短信、接打电话、看相册，并能进入远程桌面；配对要同时支持局域网和 VPN 组网。当时定的：形态为屏幕右上角菜单栏；第一期为配对、短信、电话、远程桌面，相册第二期；电脑端界面与协议用 Flutter，平台相关部分用原生代码；远程桌面用从 RemoteSurface 拆出的 RemoteSurfaceKit。

本篇只定义**手机网关与电脑端之间的协议**，是两端分头实现的共同契约。状态：网关（手机一侧）和电脑端（macOS、Android、iOS）都已实现；哪些在真手机上验过，以各节的记录为准（例如“通话延迟”是 G100 上的实测）。没写明验过的，不能据本篇宣称可用。

复用的现有能力（复用优先）：

- 短信：`AndroidSmsBridge`（`op: sms`，见 [107](https://github.com/kevinzhow/Rungic/blob/main/docs/107-android-sms.md)）。
- 通话：`CallDaemon`（抽象 socket `com.rungic.calls.v1`：`status`、`dial`、`hangup`、`answer`、`dtmf`、`audio` 双向 24 kHz PCM）与 `InCallBridge`（`com.rungic.incall.v1`），见 [63](https://github.com/kevinzhow/Rungic/blob/main/docs/63-call-proxy.md) 与 Rungic 的 `agent/assistant/skills/rungic-messages-calls/calls.md`。
- 远程桌面：Rungic 的 `agent/workspace/rungic-remote`（RemoteSurface Host，`127.0.0.1:3390`，账号 `rungic` 与随机密码）。
- 网络：独立网络模式的 pasta（[116](https://github.com/kevinzhow/Rungic/blob/main/docs/116-own-network.md)）；G100 上的 VPN Agent 在容器内自己的一层 pasta 网络中运行，只开本机代理。

网关 `rungic-link` 运行在 Linux 容器的桌面用户下，不需要 root；需要 root 的操作仍由安卓侧已有守护进程完成，网关只经它们已有的本地 socket 调用。

## 1. 身份

- 每一端有一把长期 P-256 密钥和一张自签名证书（有效期 100 年，CN 任意），生成一次后永不重签：`openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 -subj /CN=rungic-link`。**身份 = 证书 DER 的 SHA-256**，下文记作 `id`，以小写十六进制表示。（用整张证书而不是公钥信息，是为了两端都不必解析 ASN.1：Python `getpeercert(binary_form=True)` 与 Dart `X509Certificate.der` 直接可得。）
- 手机：密钥与证书在 `~/.config/rungic-link/identity/`（0600）。已配对电脑列表在 `~/.config/rungic-link/peers.json`（0600）：`id`、名称、平台、允许的能力、配对时间、最近一次连接的时间与路径。
- 电脑：私钥放系统安全存储（macOS 和 iPhone 用钥匙串，仅本机、不同步；Android 用 Android Keystore 里的密钥加密；Windows、Linux 版还没有）。已配对手机记录 `id`、名称、**用户选的那一个地址**（见 §2）和手机最后报告的端口。
- 证书不靠 CA 校验，只比对 `id`。地址可以随时变化，身份不变。

## 2. 发现与地址

- **局域网**：手机经安卓 NSD 注册 `_rungic-link._tcp`，端口为网关当前端口，TXT：`v=1`、`id=<id 前 16 位>`、`name=<手机名称>`。容器内 pasta 不收发组播，所以注册由安卓侧完成（给平台桥加一个注册/注销操作）。
- **VPN**：由用户填写组网名（例如 `g100.gateway.example`）或组网地址，按下面“填写的地址”连；电脑不读 VPN 的设备列表，也不替用户试别的地址（见“实现（电脑端第一版）”的“发现”）。只有配对时填的地址没带端口，才先问一次那台主机上有哪几台手机（`info` 的 `phones`，见“电脑端：几台手机”的“一台主机上有几台手机”）。
- **手填**：IP 或域名。
- **用户选哪条路就只走哪条路，电脑不偷偷换**（2026-12-22 Kevin：“我们填什么就用什么连，而不是说偷偷切换”）。配对时选的方式就是这台手机的连接方式，以后只在设置里由用户改：
  - **填写的地址**（组网名、组网地址或别的 IP/域名，可带端口）：只连这个地址和端口（没填端口时用手机最后报告的端口）。不看局域网广告，连不上也不换别的地址，显示“不在线”和原因。
  - **局域网里找到的手机**：跟着这台手机的 NSD 广告走（按 `id` 前 16 位对上），DHCP 换了地址也能跟上；广告里这台手机有几个地址就并行连，先完成 TLS 且 `id` 匹配的胜出。一时看不到广告时连它上次在局域网里的地址。不换到组网或别的地址。
  - 电脑不把别的路上见过的地址记进配对记录。旧版本把每次连上的局域网地址都加在配对时的地址前面、一起竞速；新版本读到这样的记录时只留配对时的那个（列表最后一个）：填写的地址原样保留，配对时是局域网的留最新的局域网地址，其余删掉。
  - 设置页显示连接方式和地址（例如“填写的地址 · 198.51.100.26”“局域网 · 192.0.2.207”），可以换一个地址，或在局域网看得到这台手机时改用局域网；换了就只走新的那条路。
  - 填写的地址不按名字或网段认作 VPN 组网，一律显示为“填写的地址”（2026-12-24 拆仓时去掉了那条规则：它只认一家 VPN 的名字和网段）；旧记录里存成组网的仍显示“VPN 组网”。经组网进来的连接在网关看来都来自 127.0.0.1（见“实现（第二片）”）。

## 3. 传输

- 一个 TCP 端口，默认 **47390**，网关配置项 `port` 可改；当前端口由 NSD 记录和 `hello`（§5）告诉电脑。TLS 1.3，双向证书。
- 用 **ALPN** 区分连接用途，每种用途一条独立的 TLS 连接，避免大流量拖慢实时流：

| ALPN | 用途 | 需要已配对 |
| --- | --- | --- |
| `rl-pair/1` | `info` 探测、配对 | 否 |
| `rl-ctl/1` | 请求、响应与推送 | 是 |
| `rl-audio/1` | 一路通话音频 | 是，且允许“电话” |
| `rl-rdp/1` | 一路远程桌面 RDP 字节流 | 是，且允许要看的那块屏：`desktop` 要“远程桌面”，`android` 要 `android`（§5.4） |
| `rl-file/1` | 一次文件传输：电脑上的文件放进手机（存入下载或安装 APK），或取回手机共享存储里的一个文件（§7a，docs/124 §7） | 是，且允许 `android` |
| `rl-media/1` | 相册（第二期，本篇只占位） | 是，且允许“相册” |

- 客户端证书：`rl-pair/1` 连接**不出示**客户端证书（证书放在 `pair.begin` 里）；其余连接**必须出示**。网关的 TLS 设置为“可选客户端证书”，信任锚就是已配对电脑的证书本身（自签名证书可直接作信任锚，`peers.json` 变化时重建 TLS 设置）：出示了未配对证书的连接在握手时即失败。握手后网关再核对：非 `rl-pair/1` 必须带证书、该能力已被允许；不满足时发一行错误（§5 格式，`code: not_paired` 或 `not_granted`）后关闭。TLS 1.3 下电脑先走完自己那一侧的握手，网关的拒绝随后才到，电脑看到的是对的手机（证书 id 对上）一句话没说就关了连接；电脑端把这和 `not_paired` 一样当作“手机已经移除了这台电脑的配对”，提示重新配对（设置里移除这台手机，再添加手机），别的原因照旧写“手机不在线：原因”（2026-12-24 起；以前一台网关模式的手机移除了这台电脑后，电脑端写的是“手机不在线：closed before hello”）。12-20 已用 Python 3 `ssl` 与 openssl 生成的证书验证这一组合（已配对通过，未配对在握手时拒绝；无证书的握手通过，随后得 `not_paired`）。
- 网关只监听容器内地址。局域网：独立网络模式的 pasta 把网关端口与 22 一起转发进容器（第二片）。共享安卓网络时网关只听 127.0.0.1，**不支持局域网访问**（见“实现（第二片）”）。
- VPN 组网入站不在本仓库：Rungic 手机上由 Rungic 自带的 root 服务 `rungic-link-mesh`（默认不启用）把一款 VPN 的入站原样转到网关端口。它只认那一款 VPN 的 Agent 进程；三种情况的判断、测试和待验见 Rungic 的 [docs/123](https://github.com/kevinzhow/Rungic/blob/main/docs/123-rungic-link.md)。网关本身不绑定组网地址。

## 4. 配对（`rl-pair/1`）

帧格式同 §5（每行一个 JSON）。电脑是发起方。配对过程中电脑接受任意服务端证书，但记下其 `id`；电脑在 `pair.begin` 里附上自己证书的 DER，手机由此得到电脑的 `id`。电脑此时并未证明持有私钥，但之后的每条连接都要用该证书完成 TLS 客户端认证，中间人换掉证书会让 6 位数字对不上，原样转发则之后无法冒充。

1. 电脑 → `{"id":1,"op":"info"}`；手机 → `{"id":1,"ok":true,"v":1,"product":"rungic-link","name":"G100","phoneId":"<id>","pairing":true}`。`pairing` 表示手机此刻是否收配对：在“连接电脑”界面，或 Rungic 助手连着（§10a）。同一台主机上还有别的手机时多一个 `phones`（见本节末尾）。只探测时到此关闭。
2. 电脑生成 32 字节随机数 `nM`，发 `{"id":2,"op":"pair.begin","name":"Kevin 的 MacBook","platform":"macos","cert":"<base64 证书 DER>","commit":"<hex SHA-256(nM)>"}`。手机不在“连接电脑”界面时回 `code: not_pairing`。
3. 手机生成 32 字节随机数 `nP`，回 `{"id":2,"ok":true,"nonce":"<hex nP>"}`。
4. 电脑发 `{"id":3,"op":"pair.reveal","nonce":"<hex nM>"}`。手机核对 `SHA-256(nM)` 等于第 2 步的 `commit`，不等则回 `code: bad_commit` 并结束。
5. 两端各自计算 6 位数字：`code = uint32_be(SHA-256("rungic-link-pair-v1" ‖ phoneId ‖ macId ‖ nP ‖ nM)[0..4]) mod 1000000`，左补零。`phoneId`、`macId` 为 32 字节原始摘要，`‖` 为字节拼接。两端同时显示。
6. 手机上显示电脑名称、6 位数字和可勾选的能力（短信、电话、远程桌面、Android 画面都默认勾选，不要的取消，见 §5.4；相册第二期），用户核对一致后点“一致”。电脑上用户也点“一致”，电脑发 `{"id":4,"op":"pair.confirm"}`。
7. 手机在**两边都确认后**写入 `peers.json`，回 `{"id":4,"ok":true,"grants":["sms","calls","desktop"]}`。任一边取消（手机点“不一致”或 10 分钟没点），手机回 `code: rejected` 并关闭。电脑收到成功后保存手机 `id` 与本次地址。

**一个地址，几台手机**（2026-12-29）。网关模式（§10）的主机上可以有几台手机，每台一个网关、一个端口。这台主机上**另一个**网关也登记了手机时，`info` 的回复多一个 `phones`，列出这台主机上的手机；没有别的手机时不带这个字段，和以前一样：

```
{"id":1,"ok":true,"v":1,"product":"rungic-link","name":"moto X70 Air Pro","phoneId":"<A>","pairing":true,
 "phones":[{"name":"moto X70 Air Pro","phoneId":"<A>","port":47390,"connected":true,"pairing":true},
           {"name":"G100S","phoneId":"<B>","port":47392,"connected":false,"pairing":false}]}
```

- 按端口从小到大排。答话的网关自己有手机时也在里面；没登记手机的、没在运行的网关不在里面。
- `connected`：手机此刻连着它的网关。`pairing`：连着，并且没在暂停配对（§10）。
- 选中一台后，电脑拨同一个主机的 `port`，核对证书是那个 `phoneId`，再从第 1 步开始配对。列表只是提示：6 位数字算进了证书，列表写错了也配不到别的手机上。
- 能连到这个端口的人都看得到这些手机的名字和连没连着（原来只看得到一台的名字）。
- 旧的电脑端不认识 `phones`，照旧和它连的那个端口上的手机配对。

能提供的能力由网关定（`gateway.offered_grants`）：网关所在的电脑没装 `rungic-remote`（没有 Linux 桌面可看）时，配对不列出“远程桌面”，`pair.confirm` 回的 `grants` 里也没有它。网关模式（§10）就是这样。

说明：先承诺后揭示的随机数让中间人无法在看到对方随机数后挑选密钥去凑同一串数字，每次尝试猜中的概率为百万分之一（与蓝牙“数字比较”配对同理）。同一个来源 10 分钟内配对失败 3 次后，手机暂停接受配对 10 分钟。

同一时间只配对一台电脑：另一台电脑发 `pair.begin` 得到 `busy`（`another computer is pairing`；失败太多的暂停也是 `busy`，`message` 以 `too many` 开头）。同一台电脑（证书相同）再发 `pair.begin` 时，新的一次顶替旧的一次：旧连接收到 `code: superseded` 后被关闭，手机上旧的数字立即撤下，只显示最新的。被顶替的那次不算失败，不计入上面的 3 次；新的一次失败照常计数。`rungic-link pair` 的控制事件 `confirm`、`failed`、`paired` 都带 `request`（请求编号）；命令行提问前先读完已到的事件，已经结束的请求、或同一台电脑已有更新请求的旧请求不再提问；回答一个已不在等待的请求时网关回 `{"event":"gone","request":n}`，命令行显示“这次配对已经断开，不用回答；等电脑重新发起。”（2026-12-22，Kevin 的 OPPO 配对时，人去别的应用看数字，客户端的配对连接被系统断开，又重新发起，命令行却还在问已断开的那次。）

电脑端在配对进行中（从连接到结束）保持在线：Android 上这段时间前台服务也开着（见“实现：Android 客户端”）。

移除：手机端“已连接的电脑”中移除一台，即从 `peers.json` 删去并立刻断开其所有连接；电脑端移除只删本地记录，并发 `{"op":"peer.forget"}`（若在线）。

## 5. 控制连接（`rl-ctl/1`）

**帧**：UTF-8，每行一个 JSON 对象，`\n` 结尾，单行不超过 1 MiB。与 Rungic 现有本地 socket 的 NDJSON 一致。

- 请求：`{"id":<整数>,"op":"<名称>",...参数}`；`id` 由电脑分配，连接内唯一。
- 成功：`{"id":<同上>,"ok":true,...结果}`。
- 失败：`{"id":<同上>,"ok":false,"error":{"code":"<代码>","message":"<给人看的说明>"}}`；需要电脑端区别处理时另带 `"reason"`（见 §5.4 的 `locked`、`background`）。
- 推送：`{"event":"<名称>",...}`，没有 `id`。
- 心跳：任一方 30 秒无数据时发 `{"op":"ping"}`，对方回 `{"op":"pong"}`（无 `id`）；90 秒无任何数据视为断开。

**错误代码**：`invalid`（参数错）、`not_paired`、`not_granted`、`unavailable`（底层服务不在，例如平台桥未连接）、`busy`、`failed`（底层执行失败，`message` 带原因）、`not_found`、`emergency`（紧急号码，请用手机拨打）。

连接建立后网关先推一条 `{"event":"hello","v":1,"name":"G100","port":47390,"grants":[...],"device":{...}}`，`device` 同 `device.status` 结果；`port` 是网关当前端口，电脑存入配对记录。端口改了以后，电脑在局域网（NSD）或组网上连通一次即可更新；两条路都没有新记录时退回默认端口。

网关模式（§10）的网关在 `hello` 里（与 `device` 同级）和 `device.status` 的回复里多一个 `phoneLink`，说手机此刻有没有连着网关；手机上的网关不带这个字段。

### 5.1 设备

- `device.status` → `battery`（0–100）、`charging`、`network`（`wifi`/`cellular`/`none`）、`signal`（0–4，可缺）、`sims`（`[{"subscription":1,"label":"中国电信","defaultSms":true,"defaultVoice":true}]`：活动的卡；`label` 是安卓设置里显示的卡名，没有时用运营商名；手机设成每次询问时没有哪张是默认）。
- 推送 `device.status`：上述字段任一变化时，最多每 30 秒一次。

### 5.2 短信（需要 `sms`）

- `sms.threads {limit?=50, before?}` → `threads: [{"address","last":{消息},"count","unread","contact"?}]`，按最后一条时间倒序；`before` 为毫秒时间戳，用于翻页。`contact` 是会话里最新一条带名字的消息的 `contact`。
- `sms.list {address, before?, limit?=50}` → `messages: [消息]`、`truncated`。
- **消息**：`{"id","address","text","date"(毫秒),"box":"inbox"|"sent","read","subscription"?,"contact"?}`，字段含义同 [107](https://github.com/kevinzhow/Rungic/blob/main/docs/107-android-sms.md) 的 `list`。`subscription` 是收到或发出这条的 SIM（安卓短信库的 `sub_id`，与 `sims` 和 `sms.send` 的 `subscription` 同一个编号）；安卓没记、或网关和 APK 早于它时不带。`contact` 是手机通讯录给这个号码的名字（107 的 `list`，安卓 PhoneLookup，每个号码一分钟内最多查一次）；没存的号码、发件人名字、或网关和 APK 早于它时不带。`sms.threads` 的 `last`、`sms.received`、`sms.sent` 里的消息也一样。
- `sms.read {ids}` → `{"read": n}`（2026-12-22）：把这些收到的短信在手机上标为已读（107 的 `read`），`ids` 是 `sms.list` 给的 1 到 100 个 id。电脑打开一个会话时，对其中它显示出来的未读收件调用一次。手机没写进去（旧 APK 回 `unavailable`，安卓丢掉了写入回 `failed`）就报错，电脑那边照旧算未读，不假装已读。不推送：别的电脑下次 `sms.threads` 时看到。
- `sms.send {to, text, subscription?}` → 结果字段同 107 的 `send`（`status`、`parts`、`sentParts`、`subscription`、`submittedAt`、`delivery`）。网关**不重试**；电脑端只在用户点“发送”时调用，不提供批量发送。
- 推送 `sms.received {message}`：新收到的短信。设计是在安卓侧监听短信库变化（ContentObserver），不新增 RECEIVE_SMS，不改默认短信应用；还没写，现在由网关轮询代替（见“临时做法：推送靠轮询”）；收到时不标已读（只有 `sms.read` 标）。
- 推送 `sms.sent {message}`：手机上（或任一电脑上）新发出的短信，便于多端同步。

### 5.3 电话（需要 `calls`）

- `call.status` → `calls: [通话]`、`accounts`（语音卡）。
- **通话**：`{"id","number","direction":"in"|"out","state":"ringing"|"dialing"|"active"|"holding"|"ended","since"(毫秒)}`。
- `call.dial {number, account?}` → `{"call":{通话}}`。紧急号码回 `code: emergency`（沿用 `CallDaemon` 的拒绝逻辑）。
- `call.answer {call}`（仅 `ringing`）、`call.hangup {call}`、`call.dtmf {call, digit}`、`call.mute {call, muted}`。
- 推送 `call.state {calls}`：任一通话状态变化时立即推送（来电响铃时电脑弹通知）。设计是基于 `InCallBridge` 的通话回调，不靠轮询；还没写，现在由网关每秒轮询代替（见“临时做法：推送靠轮询”）。
- 电脑要接管通话声音时开一条 `rl-audio/1`（§6）。没有开音频连接时，声音照常在手机上。

### 5.4 远程桌面（需要 `desktop` 或 `android`）

- 每块屏要它自己的能力：`desktop` 屏要 `desktop`，`android` 屏要 `android`。`desktop.*` 请求有其中一个就收；`desktop.session`、`rl-rdp/1` 再按所要的 `screen` 核对（以前 `desktop.*` 和 `rl-rdp/1` 一律要 `desktop`，只允许 Android 画面的电脑打不开 Android 画面）。
- `desktop.screens` 只列这台电脑能看的屏。网关没有 Linux 桌面（没装 `rungic-remote`，§4）时不列 `desktop`，要它的 `desktop.session` 和 `rl-rdp/1` 回 `not_found`。
- `desktop.screens` → `screens: [{"id":"desktop","name":"我的桌面"}, ...]`。第一期只有 `desktop`；助理屏 `ws-N` 等 RemoteSurface 的按屏切换协议合并后再加入。
- Android 自己的屏幕（能力 `android`，2026-12-29 起配对时默认勾选）：`desktop.screens` 多一项 `android` 及其 `state`，`screens.state` 推送，`desktop.session`/`rl-rdp/1` 的 `{"screen":"android","profile"}`，`android.wake`，`rungic-link allow/deny`：见 [docs/124](https://github.com/kevinzhow/Rungic/blob/main/docs/124-android-screen.md)。电脑端的远程桌面在任一台手机允许了其中一项时可开，也为两项都没有的网关模式手机开（2026-12-24 起，§10）：页面说在 Rungic 助手的「配对连接」里移除这台电脑、再配对一次，在「允许它用」里打开「Android 画面」（助手配对后没有按电脑的开关）；不是网关模式的手机两项都没有时照旧不能开。
- Android 屏上的输入与数据（能力 `android`，docs/124 §7）：`android.rotate`、`android.clipboard.set {text, paste?}` 与推送 `android.clipboard {text}` 只对**此刻正在看 Android 的那台电脑**（它的 `rl-rdp/1 {"screen":"android"}` 开着）有效，别的电脑回 `unavailable`；`android.files.list {path?}` 列手机共享存储的一层目录；文件的字节走 `rl-file/1`（§7a）。返回、主屏幕、最近任务、菜单、音量、电源这些键不走 rl-ctl，走 RDP 自己的按键（docs/124 §7.1）。
- `desktop.session {screen?="desktop"}` → `{"username","password","certSha256","width","height","scalePercent"}`。网关按需执行 `rungic-remote on`（只绑 `127.0.0.1`），密码只经这条加密连接交给电脑。`certSha256` 是 RDP 服务证书指纹，电脑端交给 RemoteSurfaceKit 固定，不再询问用户。
- `width`、`height`（像素）和 `scalePercent`（桌面缩放，300 即 3 倍）是手机屏幕此刻的尺寸与缩放，网关读得到时才给。电脑端**必须**正好按这个尺寸和缩放（RDP 的桌面尺寸与 desktop scale factor）请求画面，不得改变手机输出的尺寸或缩放：RemoteSurface Host 会把请求的尺寸和缩放直接用到手机的真实屏幕上。回复里没有这三个字段时（网关日志写明原因），任何请求都可能改动手机屏幕，电脑端不要自己猜一个尺寸。
- 手机桌面只有在 Rungic 应用位于前台时才有画面（KWin 画进这个应用的窗口；被别的应用、锁屏或黑屏盖住时安卓不再给它出帧）。所以 `desktop.session` 先把桌面请到屏幕上：设备后端（root）点亮屏幕、收起不需要验证的锁屏（滑动或无）、把 Rungic 调到前台，最多等 6 秒，等到 Rungic 报告在前台。锁屏要 PIN、图案或密码时，设备后端仍点亮屏幕并调出锁屏的输入界面，网关立刻回 `unavailable`，`reason` 为 `locked`，`message` 为“手机已锁屏，直接在键盘上输 PIN”；其他原因没到前台时 `reason` 为 `background`，`message` 为“手机桌面不在前台，先在手机上打开 Rungic 再试”。电脑端不连接，也就不会给出一张冻住的画面。
- 电脑端收到 `reason` 为 `locked` 时显示上面那句话和已输入的位数（只显示圆点），把电脑键盘上的数字、退格和回车逐个用 `desktop.unlock`（`{"key": "0"…"9" | "backspace" | "enter"}`）转给手机锁屏；回 `{"locked": false}` 后直接重新打开远程桌面。设备后端只在锁屏还在时注入按键，回车后等解锁最多 1.5 秒，解锁后把 Rungic 调到前台。PIN 只转发：电脑端、网关、设备后端都不存、不写日志（网关的调试日志和 actions.log 都不记这条请求的内容）。图案锁无法用键盘输入，只能在手机上解。
- 交出账号前，网关还会结束手机 KWin 里残留的触摸点（`rungic-remote release-touch`）：残留一个按下没抬起的触摸点时，KWin 不再移动指针焦点，电脑上的点击全部落空（G100，2026-12-21）。做法不点到任何东西，见“实现（第一片）”的“与契约有出入或契约未写明的地方”。

### 5.5 推送（需要 `calls` 或 `sms`，2026-12-22）

iPhone 应用在后台时会被系统挂起，连接收不到 `call.state`、`sms.received`；网关这时经推送中继和 APNs 推给它；Android 应用同样经中继，走 FCM（125 §13）。设计与部署见 [125](125-rungic-link-push.md)。

- `push.register {voipToken?, alertToken?, topic, environment, sealKey, away?}` → `{"relay": true|false}`。`voipToken`（PushKit）、`alertToken`（APNs）是小写十六进制，至少一个；`topic` 是应用的 bundle id；`environment` 为 `production` 或 `sandbox`；`sealKey` 是 32 字节密钥的 base64，网关用它加密推送里的号码和短信（125 §7）。Android 设备发的是 `platform: "android"`、`fcmToken`（代替两个令牌）、`topic`（包名）和 `sealKey`，不带 `environment`。电脑每次连上都发；网关只在登记变了（或中继还没有、丢了这台设备）时才告诉中继。`relay` 说中继现在有没有这台设备。网关把登记存在配对记录里（`peers.json`，0600），`peer.forget` 时一并删掉并告诉中继。
- `push.unregister` → `{}`。
- `push.away {away}` → `{}`：电脑到后台（`true`）或回到前台（`false`）。标了 `away` 的连接和没有连接一样：来电和新短信走推送。
- 网关推的条件：登记了推送、有对应授权、此刻没有连着或标了 `away`。新的响铃来电（每通一次）走 VoIP 推送，每条 `sms.received` 走提醒推送（Android 都走 FCM）；中继回 410（令牌失效）时网关删掉那个令牌。

## 6. 通话音频（`rl-audio/1`）

1. 电脑发一行 `{"call":"<通话 id>","format":"s16le","rate":24000,"channels":1}`。
2. 网关调用 `CallDaemon` 的 `audio`，成功后回一行 `{"ok":true,"format":"s16le","rate":24000,"channels":1}`；失败回 §5 格式的错误并关闭。
3. 之后双向都是原始 PCM 字节流：手机 → 电脑为对方的声音（通话下行），电脑 → 手机为电脑麦克风的声音（送入通话上行）。建议每次写 20 ms（960 字节）。
4. 任一方关闭连接即结束接管，声音回到手机。通话结束时网关关闭连接。

回声消除在电脑端做（macOS 用 AVAudioEngine 的语音处理）。局域网带宽约 48 KB/s 每方向；组网上若出现卡顿，再在本篇增加 Opus（新 ALPN `rl-audio/2`），不改变 v1。

## 7. 远程桌面字节流（`rl-rdp/1`）

1. 电脑发一行 `{"screen":"desktop"}`。
2. 网关连接 `127.0.0.1:3390`，成功回一行 `{"ok":true}`，失败回错误并关闭。
3. 之后双向原样转发字节，直到任一方关闭。RDP 自身的 TLS 与账号密码照常进行（§5.4）。
   连接期间网关在手机的会话总线上持有一个 `org.freedesktop.ScreenSaver` 抑制（desktop/power-policy.py 把它变成 Rungic 窗口的 FLAG_KEEP_SCREEN_ON）：电脑的输入进的是 KWin，安卓看不到，不这样手机会按安卓的息屏时间（G100 为 60 秒）黑屏，画面随之冻住。连接结束即释放；网关进程退出时随 D-Bus 连接一起释放。
4. 电脑端在 `127.0.0.1` 上开一个临时端口接这条连接，RemoteSurfaceKit 连接该本地端口。

RemoteSurface 的可选 UDP 视频在这条路上不可用，v1 只走 TCP。

## 7a. 文件（`rl-file/1`）

一条连接一次传输，需要能力 `android`（docs/124 §7.4）。路径都相对手机的共享存储（`/storage/emulated/0`），不收 `.`、`..`（开头的 `/` 去掉后照样按相对路径算），也不进 `Android/data`、`Android/obb`（Android 的 Shell 也进不去）。

- **放进手机**：电脑发 `{"op":"push","name":"<文件名>","size":<字节数>,"target":"download"|"install"}`；网关回 `{"ok":true}` 后电脑正好发 `size` 个字节；网关等手机处理完再回一行结果后关闭：`download` 回 `{"ok":true,"target":"download","path":"Download/<实际文件名>"}`（重名时手机加 ` (1)` 这样的后缀，不覆盖），`install` 回 `{"ok":true,"target":"install","message":"Success"}`；失败回 §5 的错误行（`failed` 带 `pm` 的原因，例如 `INSTALL_FAILED_VERSION_DOWNGRADE`）。`install` 只收 `.apk`。字节数上限 16 GiB；少发了字节就断开，手机删掉不完整的文件。
- **取回**：电脑发 `{"op":"pull","path":"DCIM/Camera/a.jpg"}`；网关回 `{"ok":true,"name":"a.jpg","size":<字节数>}`，随后正好 `size` 个字节，然后关闭。只取普通文件；目录、不存在回 `not_found`。
- 列目录在控制连接上：`android.files.list {path?=""}` → `{"path","entries":[{"name","dir","size","mtime"(毫秒)}],"truncated"}`，按目录在前、名称排序，最多 2000 项。
- `actions.log` 记 `android.push`（`target`、字节数）和 `android.pull`（字节数），不记文件名和路径。

## 8. 安全要求

- 网关拒绝未配对证书访问 `rl-pair/1` 以外的用途；`peers.json` 中能力未允许时拒绝对应请求。
- `sms.send`、`call.dial` 只由电脑端用户的明确操作触发；网关记录每次调用（时间、电脑名称、号码，不记短信正文）到 `~/.local/state/rungic-link/actions.log`。
- 网关和日志不得记录短信正文、通话音频、RDP 密码。
- 网关端口不在容器外的其他接口直接监听；对外只经两层 pasta 转发（局域网那层、VPN 那层）。

## 9. 未决与待验

- VPN 组网入站：转发在 Rungic 那边（`rungic-link-mesh`），实测与待验见 Rungic 的 [docs/123](https://github.com/kevinzhow/Rungic/blob/main/docs/123-rungic-link.md)。G100 组网地址是否固定未核。
- 真实去电、来电接通与通话音频只在 G100 上验证过音频接口本身（[63](https://github.com/kevinzhow/Rungic/blob/main/docs/63-call-proxy.md)）；`answer` 接通蜂窝来电未验收。
- 手机端确认界面（2026-12-23）做在 Plasma 一侧的 Agent 应用设置里（见“手机上的配对页”；页面在 Rungic 的 main 上）；安卓界面里还没有，手机在安卓界面时要先回到 Plasma。
- 远程桌面看到一半，手机上的人切到别的应用、锁屏或按电源键时，画面仍会停在最后一帧，电脑端没有提示（§5.4 只在开始时检查）。要提示需要网关在 rl-rdp 期间盯着 `foreground` 并通知电脑，协议里还没有这条事件。
- 锁屏有 PIN 等验证时，远程桌面要先在电脑键盘上输 PIN（§5.4）。让 Rungic 在锁屏之上显示（`setShowWhenLocked`）可以不解锁就看，但等于锁着的手机屏幕上谁都能用 Linux 桌面，要不要做由 Kevin 决定。
- 相册（`rl-media/1`）、通话记录、通知镜像在后续版本定义。

## 10. 网关模式

没有 root 的普通 Android 手机上跑不了网关。这时网关跑在另一台 Linux 电脑上（下面叫“网关的电脑”）：手机上的助手应用（Rungic 的，不在本仓库）从手机拨到这台网关，电脑照旧按 §2–§7 连这台网关。对电脑来说协议不变，只多下面几处。

### 怎么启用

- 只有设了环境变量 `RUNGIC_PHONE_LINK`（登记的手机所在的目录，里面是 `phone.json`，0600）时网关才进网关模式：`gateway.from_settings` 这时才载入 `phone_link.py`，并多提供三个 ALPN：`rl-phone-pair/1`、`rl-phone/1`、`rl-phone-data/1`。
- 同时要设 `RUNGIC_SERVICES_LINK`（网关运行目录里的 unix socket，手机上的本机服务经它走）和 `RUNGIC_SERVICES_TOKEN_FILE`（手机交来的服务令牌，0600，不进日志）。缺一个时网关不启动。
- 设这些变量的是主机工具 `gateway/bin/rungic-gateway`（从 Rungic 拷来；`rungic-gateway serve`）。手机上的网关（`gateway/systemd/rungic-link.service`）不设它们；它设的是另一个变量，助手在那里只管确认配对（§10a）。
- 网关和手机助手之间的链路（三个 rl-phone ALPN：登记、控制连接、数据连接）由 Rungic 的网关模式设计文档（[Rungic docs/129](https://github.com/kevinzhow/Rungic/blob/main/docs/129-gateway-mode.md)）规定，本篇不重复。

### `phoneLink` 与 `phone.link`

- `hello` 和 `device.status` 的回复里的 `phoneLink`（§5）：`{"state":"up"|"down","via":"wifi"|"usb"|null,"since":<毫秒>|null,"host":<手机连来的地址>|null}`。
  - `state`：手机此刻有没有连着这台网关。
  - `via`：手机走 Wi-Fi 还是数据线连来；`down` 时为 null。
  - `since`：这个状态从什么时候起。网关启动后手机还没连来过时，四个字段是 `down` 和三个 null。
- 手机连上或断开时，网关向每条控制连接（不分能力）推 `{"event":"phone.link","state":…,"via":…,"since":…,"host":…}`，字段同 `phoneLink`，放在顶层。`device.status` 的推送（§5.1）不带 `phoneLink`。
- 手机的控制连接 15 秒没有数据时网关发 ping，45 秒没有任何数据就算断开，推 `down`。
- 手机没连着时，网关经服务链路找手机上的本机服务立刻得到 `unavailable`（1 秒内，`test_phone_link.py`），不等超时；要经手机的请求随之失败。电脑按 `phoneLink` 告诉用户是怎么回事，不靠猜单个请求的报错。

### 配对

和 §4、“手机上的配对页”不同的地方：

- 手机连着这台网关时一直可以配对，不用先打开配对页：`info` 的 `pairing` 为 true，`pair.begin` 的电脑名、6 位数字和可选的能力交给手机上的助手，手机上点“一致”才配上。
- 手机没连着时，`info` 的 `pairing` 为 false，`pair.begin` 回 `unavailable`（`the phone is not connected to its gateway`）。
- 等手机确认最多 10 分钟，和 §4 一样。
- 连着 3 次没配上（不一致、超时、电脑离开）后暂停配对 10 分钟：`info` 的 `pairing` 为 false，`pair.begin` 回 `busy`，`message` 以 `too many failed pairings` 开头。手机上可以提前恢复。暂停结束时（到时或提前恢复），§4 按来源计的锁定也清零。同一台电脑重新发起、顶替了旧的那次，不算没配上。
- 网关的电脑上控制 socket 的配对模式（`rungic-link pair`）开着时，先由它回答，不问手机。

### 几台手机

2026-12-29。一台主机可以接几台手机：每台手机一个网关实例，各有自己的端口、证书、登记的手机、令牌、配对的电脑、暂停和 Android 画面。一台停了或暂停了，别的不受影响。

- **端口**：一个实例占两个端口，自己的 N 和 Android 画面的 N+1。第一台是 47390，下一台是 47392。挨着已有实例的端口不收，47398 也不收（数据线在手机那头用它）。
- **加一台**：在主机上运行 `rungic-gateway add-phone`。它先用还没有手机的实例，没有就挑下一对空的端口，建好、启动，写出地址，等手机来登记。别的手机的网关不重启。手机的助手里填它给出的地址，带端口。
- **列表**：`info` 的 `phones`（§4）。网关每次现问：`RUNGIC_USER_RUNTIME_DIR` 下每个 `rungic-gateway-*/rungic-link.sock` 发一次 `phone.status`，同时问，最多等 0.5 秒；没回话的不列。没有另存一份清单。
- **升级**：`rungic-gateway install` 换掉代码后，把每个 enable 了的实例都重启，因为它们跑的是同一份代码；每台手机断开几秒。没起来的会写出名字，并以失败退出。
- **看**：`rungic-gateway status` 列出每个实例，带 `--port` 只看一个。
- **移除**：只有一台手机时 `rungic-gateway forget-phone` 照旧；有几台时要带 `--port`，不带就列出各台的命令，什么也不做。`pair-phone` 不带 `--port` 时找还没有手机的那个实例，都有手机时同样要说是哪一台。
- **手够不着手机**：`rungic-gateway confirm 数字`，不用知道是哪个端口。它把数字交给每个在运行的网关，只有正显示这六位的那个会确认，别的请求继续等。
- 退回一台：`systemctl --user disable --now rungic-gateway@47392`。它的目录留着，这个端口也留给它。

### 能力

- 按 §4：网关的电脑没装 `rungic-remote` 时不提供“远程桌面”。网关模式下手机上没有 Linux 桌面可看；网关的电脑上没有 `rungic-remote` 时，配对列出的是短信、电话和 Android 画面。
- 只允许 Android 画面的电脑也能打开 Android 画面（§5.4）。

### Android 画面只走数据线

- 网关模式下，Android 画面（docs/124）只在手机用数据线插在网关的电脑上时才有。
- 没插时 `desktop.session {"screen":"android"}` 和 `rl-rdp/1 {"screen":"android"}` 回 `unavailable`，`message` 说要把手机用数据线插到网关的电脑上（写出它的主机名）。
- 画面尺寸是手机屏幕的实际尺寸按 scrcpy 的规则缩到 `profile` 的长边（`lan` 1920、`mesh` 1600），`scalePercent` 为 100（`backends.scrcpy_size`）。还读不到屏幕尺寸时用默认尺寸（`backends.PROFILES`）。
- 插线的状态由 `rungic-gateway` 写进 `RUNGIC_SCREEN_CABLE` 指的 `cable.json`。Android 画面的 Host 是网关的电脑自己的：`RUNGIC_ANDROID_HOST_CONFIG`、`RUNGIC_ANDROID_HOST_PORT`、`RUNGIC_ANDROID_HOST_UNIT`，`systemctl --user` 用 `RUNGIC_USER_RUNTIME_DIR`。这些变量也由 `rungic-gateway serve` 设；没设时和手机上的网关一样。

### 电脑端

- `app/lib/src/protocol/models.dart` 的 `GatewayLink` 读 `phoneLink` 和 `phone.link`，`PhoneLink.gatewayLink` 是它的当前值。
- 状态行写“经 <网关地址>”，不写走哪条路。网关地址照用户填的原样显示（§2）。
- 手机没连着网关时，状态行写“经 <网关地址> · <手机> 没连上 <网关地址>”，页面上方说短信、电话、通话声音都停着，来电这台电脑也收不到（`lib/src/ui/shell.dart` 的 `statusLine`、`OfflineNotice.gatewayDown`）。
- 手机连回网关（`phone.link` 从 `down` 到 `up`）时，这台电脑重新取一次短信列表、`call.status` 和 `desktop.screens`；已经打开过的会话如果列表里有更新的短信，也重新取，但不标已读。判断用 `PhoneLink.reachable`：这台电脑连着网关，并且网关没说手机断开（2026-12-25：原来只在这台电脑自己连上网关时才取，手机断开又连回后内容停在断开前）。从别的应用回到 Link 时（所有平台一样）也重新取短信列表和 `call.status`，没连上的马上再连一次，不等下一次重试（`lib/src/app/phones.dart` 的 `catchUp`，`test/catch_up_test.dart`）。
- 配对时的 `unavailable` 说“手机现在没连着网关，配不了：等它连回网关再试。”（`lib/src/ui/pair_page.dart` 的 `pairingProblem`）。配对页的提示说网关模式的手机会自己弹出数字（见“手机上的配对页”的“电脑端”）。
- 远程桌面：网关模式的手机既没允许 `desktop` 也没允许 `android` 时，远程桌面照样能打开，那台手机那一组说在 Rungic 助手里怎么允许「Android 画面」（§5.4，`lib/src/ui/desktop_page.dart` 的 `NoScreens`，`test/desktop_list_test.dart`）。
- 设置里 `android` 这一项的名字跟着网关列出的屏走：`desktop.screens` 里有 `android` 时叫「Android 画面」，没有时叫「取放文件」，和 Rungic 助手的说法一样（`lib/src/ui/settings_page.dart` 的 `_grantName`，`test/rungic_ui_test.dart`）。

### 代码与测试

- 网关：`gateway/rungic_link/phone_link.py`（rl-phone ALPN、服务链路、手机上的配对确认）；`gateway.py`（`RUNGIC_PHONE_LINK`、`phoneLink`、能力与屏）；`backends.py`（数据线与画面尺寸）；`pairing.py`（由谁确认配对）。
- `gateway/tests/test_phone_link.py`：在 127.0.0.1 的真实 TLS 1.3 上，用 Python 写的助手替身登记、交令牌、保持控制连接、转发服务；配对、暂停、顶替、电脑离开；证书只在自己的 ALPN 上算数；移除手机；不设变量时没有这一切。经 Rungic 自己的客户端（网关自带的副本，`gateway/platform/`）走服务链路的端到端那一条也在这里。
- `gateway/tests/test_rungic_link.py`：能力与屏、数据线与画面尺寸、电脑离开时立即结束配对。`app/test/gateway_mode_test.dart`：状态行与断开提示、不带 `phoneLink` 的网关照旧、`phoneLink` 的宽松读法。
- `rungic-gateway` 自己的测试在 `gateway/tests/test_rungic_gateway.py`（从 Rungic 拷来）。
- `gateway/tests/test_several_phones.py`：几台手机。`phones` 什么时候有、顺序、断开和暂停的手机、停掉的和不回话的网关；`add-phone` 挑端口，`install` 重启谁，`status`、`forget-phone`、`confirm` 找对实例；最后一条起两个真的 `serve` 进程，两台手机、一台电脑走一遍。
- 本篇不记网关模式的实机验收：没写明验过的，不能据本篇宣称可用。

## 10a. 手机上的网关：助手确认配对

2026-12-28。有 root 的手机（G100）自己跑网关，配对原来只能先打开“连接电脑”或用 `rungic-link pair`。装上同一个 Rungic 助手后，手机亮着、锁着都随时能配对：有设备请求，助手自己弹出 6 位数字和 一致 / 不一致。助手在这里**只**是确认的人和“配对连接”列表；短信、电话、桌面、Android 画面仍走网关自己的本机后端，助手在不在都一样。

- **启用**：`RUNGIC_PHONE_CONFIRM=<目录>`（里面是 `phone.json`，格式同 §10），由 `gateway/systemd/rungic-link.service` 设。和 `RUNGIC_PHONE_LINK` 不能同时设。在 `~/.config/rungic-link/environment` 里写一行空的 `RUNGIC_PHONE_CONFIRM=` 就关掉，和以前一样。
- **和 §10 的不同**：只提供 `rl-phone-pair/1` 和 `rl-phone/1`，没有 `rl-phone-data/1`、服务 socket 和令牌（`token` 被拒）；`hello`、`device.status` 不带 `phoneLink`，也不推 `phone.link`；`info` 从不带 `phones`；登记不改网关的名字。登记的 `info` 带 `role: "confirm"`（网关模式是 `"gateway"`）。
- **登记（一次，不用终端）**：助手自己在 `127.0.0.1:47390` 找网关，不填地址。人先打开“连接电脑”，再在助手里点“登记”。“连接电脑”把它当一次没有能力可选的请求显示（名字“Rungic 助手”），两边数字一样，两边点“一致”。没人开着配对页时回 `not_pairing`。重装过的助手同样登记一次，顶替旧的。
- **配对**：助手连着就一直开着，等 10 分钟，连着 3 次没配上暂停 10 分钟（同 §10）。“连接电脑”或 `rungic-link pair` 开着时先由它们回答，同样等 10 分钟。手够不着手机时用 `rungic-link confirm 数字` 代点「一致」：只认电脑上显示的那六位，不一样就不确认，请求继续等。助手没连着时和没装一样：`not_pairing`。
- **别的应用**：手机上任何应用都到得了 `127.0.0.1`，组网转发进来的连接也从本机来，所以来源地址不算证明。登记要配对页开着并且人比过数字；`rl-phone/1` 要登记过的证书，私钥在助手自己的存储里；助手认登记时的网关证书，换了就停。剩下的：谁都能发起配对，把数字弹出来，或弄出那 10 分钟的暂停。
- **助手一侧**：不走数据线、不带令牌、不拨数据连接，没有网络或换了网络都不重连；深度睡眠的时间不算“没有数据”（两头一起睡）；断了最多 15 秒重试一次。首页不出现授权方式和本机服务，免得去启动已经由 root 跑着的那些。别的手机上的助手填这台手机的地址，助手自己拒绝登记（`role`）。
- **代码与测试**：`gateway/rungic_link/phone_link.py`（`confirm_only`、`PageRegistrar`）；`helper/` 的 `GatewayHub.lookHere`、`GatewayLink`（`Registered.confirmOnly`）和页面里的 `GatewayStatus.local`。`gateway/tests/test_phone_confirm.py`，`helper/test/this_phone_test.dart`，`ThisPhoneTest.kt`；`ThisPhoneInteropTest.kt` 对着真实网关跑（设 `RUNGIC_LINK_REPO=<本仓库>`）。
- 实机还没验：G100 上从应用能不能到 `127.0.0.1:47390`、锁屏时弹出、重启后自己连回。

## 实现（第一片）

2026-12-21，手机网关 `rungic-link` 第一片：§1–§8 的网关一侧，离线测试通过；写这一片时**还没在手机上运行过**（12-22 起在 G100 上运行，见“通话延迟”），实机验收见本节末。电脑端应用不在本片。

### 代码位置

- `gateway/rungic_link/`（Python 标准库，手机容器的 Python 没有 `cryptography`；远程桌面期间保持亮屏另用手机上的 python3-dbus，没有时只是不保持）：`protocol.py`（帧、错误码、ALPN 与能力）、`identity.py`（§1 身份与 `peers.json`）、`pairing.py`（§4 配对与 `Confirmer` 接口）、`backends.py`（现有接口）、`events.py`（推送来源）、`gateway.py`（TLS 服务、ALPN 分派、rl-ctl/rl-audio/rl-rdp、本机控制 socket）、`cli.py`（`rungic-link` 命令）、`client.py`（参考客户端 `rungic-link-client`）。
- 启动脚本 `gateway/bin/rungic-link`、`rungic-link-client`，用户服务 `gateway/systemd/rungic-link.service`。Rungic 用本仓库的 `gateway/install.sh` 把它们装进 rungic-agent-screen 包（`/usr/bin`、`/usr/lib/rungic-link`、`/usr/lib/systemd/user`；包依赖有 `openssl`），装的是 Rungic 的 `packages/rungic-link/recipe.json` 固定的提交（拆仓前由 Rungic 的 `agent/workspace/CMakeLists.txt` 装到同样的位置）。
- 复用：设备状态读平台桥 `status`（电量、充电、网络）和设备后台 `telephony state`（信号），短信走 `AndroidSmsBridge`（`op: sms`，与 `rungic-sms` 同一条 `rungic_platform_transport` 路径），通话走语音助理的 `cellular_audio`（连 CallDaemon 并核对其 uid 0），远程桌面读 `rungic-remote` 的 `host.json` 与证书。
- `rungic_platform_transport`、`rungic_services`、`cellular_audio` 和 Android 屏的 Host `rungic-android-host` 是从 Rungic 原样拷来的副本，在 `gateway/platform/`（`install.sh` 装到 `/usr/lib/rungic-link/platform/`），网关先从这里载入；测试是 Rungic 的那几个，在 `gateway/tests/test_rungic_services.py`、`test_cellular_audio.py`、`test_rungic_android_host.py`。

### 运行

- 服务**默认不启用**（不在包的 `units` 里，也没有进 `desktop/services/policy.json`）：`systemctl --user enable --now rungic-link.service`。设置在 `~/.config/rungic-link/config.json`：`name`（默认主机名）、`listen`、`port`（默认 47390）。
- 监听地址：Linux 用独立网络（`/var/lib/rungic-host/network-mode` 为 `own`，见 116）时监听容器自己的全部地址；共享安卓网络时只听 `127.0.0.1`，免得直接开在手机的网卡上（§8）。不绑定 VPN 等组网地址，组网入站经转发进入容器。
- `rungic-link pair`：经 `$XDG_RUNTIME_DIR/rungic-link.sock`（0600，只接受同一用户）让网关进入配对模式，显示电脑名称、6 位数字和能力，问 y/n；命令结束即退出配对模式。`rungic-link peers` 列出，`rungic-link forget <id 前缀>` 移除并立刻断开，`rungic-link status` 看监听与连接。手机上的“连接电脑”页面走同一个控制 socket（见“手机上的配对页”），和命令行同一时间只能有一个在配对。
- 调试客户端：`rungic-link-client info|pair|call|events|rdp|audio HOST[:PORT]`，身份在 `~/.config/rungic-link-client/`，配对后每条连接核对手机 `id`。

### 临时做法：推送靠轮询

安卓还没有向 Linux 推送短信和通话变化（§5.2 的 ContentObserver、§5.3 的 InCallBridge 回调都没写），第一片的推送由网关轮询现有接口代替，只在有电脑连着时运行（后来有了推送：有设备登记了推送时，短信和电话的轮询在没有电脑连着时也跑，见 125）：

- `sms.received`/`sms.sent`：每 3 秒按时间水位查一次短信（`since` = 水位 − 120 秒，按 `(id, box)` 去重，这样发件箱在无线电回报后转入已发送也只报一次）；首次查询只定水位，不补报旧消息。
- `call.state`：每 1 秒查 CallDaemon `status`；`call.status` 与轮询共用一个跟踪器，同一变化只推一次。
- `device.status`：每 10 秒查一次，有变化时最多每 30 秒推一次。

它们都实现 `events.EventSource`；推送写好后换掉 `events.py` 里对应的轮询器，协议层不动。

### 与契约有出入或契约未写明的地方

- **hello 带 `port`、端口可配置**：按 §3、§5 实现：`hello` 多一个 `port` 字段，端口取自 `config.json` 的 `port`。
- **`device.status`**：只给拿得到的字段。`sims` 来自平台桥 `telephony` `state` 的 `sims`（2026-12-22 起的 APK 才有；更早的 APK 不给，`device.status` 也就不带 `sims`）；`charging` 表示接着外电（`plugged != 0`）；网络只区分 `wifi`/`cellular`/`none`，以太网等其他类型不给 `network`。推送格式取 `{"event":"device.status","device":{...}}`，与 hello 一致（§5.1 没写形状）。
- **短信**：平台桥 `list` 每次最多 100 条、没有 `before`，且草稿和发件箱也占名额。`sms.threads` 由最近 100 条分组（号码按 `SmsState.sameNumber` 归并），`count`、`unread` 只在这 100 条内，另给 `truncated`；`sms.list` 的 `before` 翻页也只在该号码最近 100 条内，超出时 `truncated`。草稿、发件箱、失败（`box` 不是 inbox/sent）不列出。翻得更远需要平台桥加 `before`。
- **通话**：InCallBridge 只给 `id`、`state`、`number`。`direction` 由网关第一次看到的状态推断（响铃为 `in`，拨号中或从电脑拨出为 `out`；网关启动时已接通的通话没有 `direction`），`since` 是网关看到该状态的时间；从列表消失的通话在 `call.state` 里报一次 `ended`。CallDaemon 受理拨号时通话还没进列表，`call.dial` 最多等 10 秒找到新通话后回 `{"call":{...}}`，找不到回 `{"call":null}`。`call.mute` 回 `unavailable`（InCallBridge 的 `mute` 只有 root 能调，CallDaemon 不转发）。
- **远程桌面**：`desktop.session` 在 `rungic-remote on` 之后执行 `rungic-remote geometry`，当场读手机桌面的尺寸和缩放，不写死：`width`、`height` 取 Host `status` 的 `monitors[]` 里 `index` 等于 `host.json` `monitor` 的那项；`scalePercent` 取同名 KScreen 输出（`kscreen-doctor -j`，在手机桌面的会话里运行，即 `desktop.json` 的 `wayland`、`dbus`）的 `scale` × 100（四舍五入）。读不到时会话照常给出，只是不带这三个字段，网关日志写明原因。原因：RemoteSurface Host 1.4.3 的 Plasma 后端把观看端请求的尺寸和缩放用到手机的真实输出 WL-0 上，不理会 `desktop.json` 的 `resizable: false`；不请求缩放的客户端让手机整场会话变成 1 倍缩放，正好请求 1080×2400、300% 时手机不变（G100，2026-12-21）。`rungic-remote` 未运行时才执行 `rungic-remote on`（运行中的不重启，免得踢掉正在看的人）；它的 `host.json` 若已改成别的地址，rl-rdp 连不上 `127.0.0.1:3390` 会回 `unavailable`。`certSha256` 为小写十六进制。
- **远程桌面前的准备**（§5.4）：设备后端的 `desktop-show`（`DeviceDaemon`，root）依次 `cmd power wakeup`（屏幕没亮时）、`cmd window dismiss-keyguard`（锁屏在显示时；不需要验证的锁屏就此收起，需要验证的弹出输入界面）、`am start -n com.rungic.plasma/.MainActivity -f 0x10020000`，回 `{"ok","woke","secure","locked"}`；网关随后每 0.25 秒问一次平台桥 `status` 的 `foreground`，6 秒为限。都不是输入事件。旧 APK 没有 `desktop-show` 时只等待。`keyguard-key`（root）把一个键作为 `KeyEvent`（数字为 `KEYCODE_0`…`9`，退格 `KEYCODE_DEL`，回车 `KEYCODE_ENTER`）经 `InputManager.injectInputEvent` 注入，屏幕黑了先点亮并再次调出输入界面，锁屏已解开时不注入；回 `{"locked"}`。错误帧多了可选的 `reason` 字段（`protocol.error`），让电脑端不靠解析中文提示来区分锁屏和不在前台。`rungic-remote release-touch` 在手机桌面的 KWin 上执行 `rungic-workspace-input` 的 `touch-cancel`：在所有输出之外（-32768, -32768）按下一个触摸点（id 0x7fff）再取消，做两遍。取消会结束座位上所有触摸点，持有触摸点的客户端收到 `wl_touch.cancel`；按下的那一点之下没有窗口，没有客户端收到它，所以什么也没被点到。只发取消不够：KWin 6.6.6 自己的活动触摸点列表为空时会丢掉取消，而座位上残留的点仍在（`TouchInputRedirection::cancel`）。做两遍是因为卡住的三指手势会让 `GlobalShortcutFilter` 吞掉第一次取消。`tools/system/tests/touch_cancel.py` 在无头 KWin 上验证：手指按住时另一窗口的点击落空，`touch-cancel` 后同一点击生效，两个窗口都没有收到新的触摸、按下或点击。没有复现出手机上触摸点是怎么残留的。
- **配对**：`pair.reveal` 成功回 `{"id":3,"ok":true}`（§4 未写）。手机先点“不一致”或超时时电脑还没发 `pair.confirm`，网关回 `{"id":null,"ok":false,"error":{"code":"rejected"}}` 后关闭。电脑显示数字后断开（发了 `pair.confirm` 在等手机时也一样）当即结束这次配对，手机的确认收起，别的电脑马上可以来。锁定按来源地址计（3 次失败：`bad_commit`、手机拒绝、超时、显示数字后断开），锁定期间 `pair.begin` 回 `busy`；只有配对模式下才计时 120 秒（从 `pair.begin` 起）。`platform` 取 `macos`/`windows`/`linux`/`android`/`ios`/`other`；电脑证书须能被 OpenSSL 当作信任锚载入，否则 `invalid`。`peers.json` 每项另存证书本身（base64 DER），供重建 TLS 信任锚。
- **控制连接**：网关 30 秒没收到数据就发一次 `ping`，90 秒没收到任何数据断开。没有 `id` 的 `{"op":"peer.forget"}` 直接移除；带 `id` 时先回成功再断开。超过 1 MiB 的行回 `invalid` 后断开，其余坏行回 `invalid`（`id` 为 null）并继续。
- **actions.log**：除 §8 要求的 `sms.send`（号码）和 `call.dial`（号码），还记配对、移除和 `desktop.session`（不含密码）。
- **契约文件**（Rungic 的 `quality/contracts/`；本仓库测试用的副本在 `gateway/tests/support/contracts/`）：`telephony.json` 补上 CallDaemon 的 `dial`、`answer`、`hangup`、`dtmf`、`audio`（不在手机上发送），`platform-bridge.json` 的 `status` 补充电量与网络字段的示例。`sms-list` 的请求示例把 `from` 写成必带，而 `sms.threads` 需要不带 `from` 列出全部；平台桥本身接受不带，契约是否放宽留给契约维护者决定，测试里明确断言了这一处差异。

### 离线测试

`gateway/tests/test_rungic_link.py`：配对公式的固定向量（821944 由 printf/xxd/`openssl dgst` 独立算出）、承诺不符、锁定、能力、帧错误、短信分组与翻页、通话状态与操作映射、轮询水位、设备状态；再在 127.0.0.1 上起真实网关（TLS 1.3，openssl 生成一次性身份），用参考客户端走 info → 配对（自动确认）→ 用配对证书连 rl-ctl → device.status/sms.list，平台桥与 CallDaemon 用契约替身（`gateway/tests/support/contracts.py`，Rungic `tools/contracts.py` 的副本）；未配对证书在握手时被拒、无证书得 `not_paired`；rl-rdp 原样转发到本机回显服务，rl-audio 与替身 CallDaemon 双向转接 PCM；`rungic-link pair/peers/forget` 经控制 socket 配对、列出与断开；端口来自配置、hello 带端口。

```sh
RUNGIC_SRC=<Rungic 检出> python3 -m pytest -q -p no:cacheprovider gateway/tests/test_rungic_link.py
# 2026-12-24（加入网关模式后）：87 passed；不设 RUNGIC_SRC 时 80 passed、7 skipped
```

### 实机验收（写这一片时未做）

- 在 G100 上装包、启用服务，`rungic-link status` 看监听地址；局域网与组网入站的验收见“实现（第二片）”末尾。
- 从电脑用 `rungic-link-client` 配对、`call device.status`、`sms.threads`；收一条真实短信看 `sms.received` 的时延（应在 3 秒左右）。
- 真实来电：`call.state` 响铃、`call.answer` 接通（§9 指出 answer 接通蜂窝来电尚未验收）、rl-audio 接管后双方声音；CallDaemon 读上行时 5 秒超时，电脑端须持续送 PCM（静音也送）。
- `desktop.session` 后用 RDP 客户端经 `rungic-link-client rdp` 连入；核对 `certSha256` 与 RemoteSurface Host 实际证书一致。

## 实现（第二片）：发现与入站

2026-12-21，第二片补上电脑找到并连进手机的三段：局域网的端口转发、安卓 NSD 注册、VPN 组网入站。离线测试通过；写这一片时**都没有在手机上运行过**，安卓侧代码只编译过、没有打进 APK。

### 端口从哪里来

网关的端口是桌面用户（uid 1000，与 `system/rungic-plasma` 相同）`~/.config/rungic-link/config.json` 的 `port`。两个转发方都以 root 运行，读同一个文件，守网关的规则（`gateway.config_port`：1024–65535，没写时 47390）：

- 不合规的设置：网关拒绝启动；转发方改用 47390，照常运行。
- 读法只有一份：`rungic-own-network` 的 `link_port`（不跟随末端链接、不在 FIFO 上阻塞、只读 64 KiB 以内的普通文件，只取 `port`）。`rungic-link-mesh` 加载已安装的 `/usr/libexec/rungic-own-network` 来调用它（rungic-agent-screen 依赖 rungic-plasma-bridges）。网关所在的包和它不能互相导入，`test_rungic_link.py` 核对两边规则一致。
- 不认 `XDG_CONFIG_HOME`：root 不知道用户会话的环境。网关的 `--port` 命令行参数也只影响网关自己（测试用）。

### 局域网：pasta 转发

`shared/platform/own-network.py` 把 pasta 的入站从 `-t 22` 改为 `-t 22,<端口>`，细节见 [116](https://github.com/kevinzhow/Rungic/blob/main/docs/116-own-network.md)。

- pasta 的转发在启动时固定。`host` 每次启动 pasta 前重读端口，所以改端口要等 pasta 下次启动：重启 Linux，或在 Linux 里以 root 结束 `/run/rungic-own-network/status.json` 记的 pasta（约 1 秒后按新端口重启，期间 Linux 的所有连接会断）。`status.json` 的 `linkPort` 是当前转发的端口。更新 rungic-plasma-bridges 本身也要重启 Linux 才生效：运行中的 `host` 还是旧代码。
- 网关没开时端口也转发，连上即断；开网关不必重启。
- 端口被安卓上别的程序占了：pasta 若因此一启动就退出，下一次不带这个端口启动（22 和 Linux 的网络照常），网关从局域网不可达，`status.json` 的 `linkPort` 为 null，原因在 `/var/log/plasma/own-network.log`。pasta 绑不上一个端口时是否整体退出取决于 passt 的版本，未在手机上核对。
- **共享安卓网络时不支持局域网访问。** 这时容器就在安卓的网络命名空间里，网关按 §8 只听 127.0.0.1（不直接开在手机的 Wi-Fi、蜂窝和 VPN 网卡上），也就不注册 NSD。要局域网访问就打开“独立网络”（默认打开）。`config.json` 的 `listen` 仍可手动改成别的地址做调试，此时网关会注册 NSD，但这不是支持的用法。

### 局域网：NSD

- 平台桥新增 `nsd-register`、`nsd-unregister`（`quality/contracts/platform-bridge.json`；会改状态，手机上的契约检查不发）。安卓侧 `AndroidNsdBridge` 在 PlatformBridge 的接受线程里直接处理（不经 UI 线程），用 NsdManager 注册：
  - 只接受 `_rungic-link._tcp`，每个类型一条注册；
  - 同样的名称、端口和 TXT 再来一次时，回当前状态：`registering`、`registered`，或 `failed` 加 NsdManager 的 `code`；
  - 其余情况先注销旧的再注册；回复里的 `name` 是 NSD 实际注册的名字（重名时会改名）；
  - 平台桥关闭（Activity 销毁）时注销全部。
- 网关（`rungic_link/discovery.py`）开始监听后，监听地址不是回环就注册：实例名为手机名称（截到 63 字节），TXT `v=1`、`id`=手机 id 前 16 位、`name`=手机名称。每 30 秒重发一次：应用进程结束时安卓会撤掉注册，应用回来后靠这一次补回。停止时注销。没有平台桥时网关照常运行，日志只在状态变化时记一行。
- 平台桥只在 Rungic 应用的 Activity 活着时存在。应用被关掉期间手机不能被发现，但已知地址照常可连（pasta 不依赖应用）。

### VPN 组网入站

网关只听容器地址（`default_listen`）。从 VPN 进来的连接由平台转发到网关端口：Rungic 手机上是 Rungic 自己的
`rungic-link-mesh`（root 服务，默认不启用，在 Rungic 仓库里，不在本仓库）；别的平台各自配置转发。转发方按
`config_port` 的规则读网关端口（`gateway/rungic_link/gateway.py`）。

### 启用

- 局域网：打开“独立网络”（默认）并启用网关（`systemctl --user enable --now rungic-link.service`）。要被发现，Rungic 应用须是带 `AndroidNsdBridge` 的新 APK；旧 APK 回错误（`Unsupported operation`，或应用不在前台时的“请先返回 Plasma Mobile”），网关记一行后照常运行，电脑只能手填地址。
- 组网：`sudo systemctl enable --now rungic-link-mesh.service`。
- 改端口：改 `config.json` 的 `port`，重启网关；mesh 2 秒内跟上；局域网要等 pasta 重启（见上）。

### 离线测试

- `gateway/tests/test_rungic_link.py`：
  - 转发方与网关的端口规则一致；注册请求的 TXT 与长名截断；
  - 对平台桥契约替身注册、定时重发、停止时注销；没有平台桥、监听回环时不注册；网关启动和停止时注册、注销。
- `rungic-link-mesh` 的测试（假的 `/proc`、跟随 Agent 重启、原样转发、默认不启用）在 Rungic 的 `tools/tests/test_rungic_link_mesh.py`。
- Rungic 的 `tools/tests/test_own_network.py`：pasta 的 `-t 22,<端口>`；带着端口一启动就退出时下一次不带它；端口读取规则（越界、非整数、坏 JSON、过大的文件、末端链接、FIFO、没有 uid 1000）。
- Rungic 的 `tools/tests/test_platform_bridge_contract.py`：契约里改状态的操作只按 `op` 匹配，示例都符合契约。
- 安卓：在 build-host 上用 JDK 21 和 android-36 的 `android.jar` 编译了全部应用源码（`aapt2 link` 生成 R、`javac -source 8 -target 8`、`d8 --min-api 30`），通过。没有打 APK（缺原生库与 OCR 资源），没有装到手机。

```sh
# 本仓库
RUNGIC_SRC=<Rungic 检出> python3 -m pytest -q -p no:cacheprovider gateway/tests/test_rungic_link.py
# Rungic 仓库里
.work/venv/bin/python -m pytest -q -p no:cacheprovider tools/tests/test_own_network.py tools/tests/test_platform_bridge_contract.py tools/tests/test_contract_checks.py tools/tests/test_rungic_link_mesh.py
```

### 实机验收（第二片，写时未做）

- 局域网转发：装新的 rungic-plasma-bridges 后重启 Linux；`/run/rungic-own-network/status.json` 的 `linkPort` 为 47390，安卓侧 `netstat -ltn`（root）有 47390 在监听；从电脑 `rungic-link-client info <手机局域网 IP>` 得到 `phoneId`。改端口后结束 pasta，`linkPort` 跟着变。
- NSD：装带 `AndroidNsdBridge` 的 APK；网关日志出现 `discovery (_rungic-link._tcp): registering` 后变 `registered`（下一次重发时）；电脑 `dns-sd -B _rungic-link._tcp` 或 `avahi-browse -rt _rungic-link._tcp` 看到实例、端口和 TXT；停网关后实例消失；强行停止应用后消失，应用回来后 30 秒内重新出现。核对 Android 16 是否对 NsdManager 注册要求额外权限。
- 共享网络：关掉“独立网络”重启 Linux，网关只听 127.0.0.1、不注册。
- 组网（G100）：`rungic-link-mesh check` 为 `relay`，`target` 为 10.0.2.2；启用服务后从另一台组网机器 `rungic-link-client info <G100 组网地址>`；重启 VPN Agent 后服务日志换到新 PID，仍可连；核对 Agent 那层 pasta 的参数里有没有 `-t auto`。G100 S 上再看一遍判断结果。

## 实现（电脑端第一版）：macOS

2026-12-21，电脑端应用第一版，Mac 菜单栏应用：§1–§7 的电脑一侧。离线测试通过，在 Mac mini 上构建、签名并启动过；写时**没有和手机联调过**（12-22 起和 G100 联调过通话，见“通话延迟”）。相册（`rl-media/1`）协议里还没有，界面上不显示（2026-12-22 起；之前是灰的“第二期”）。

### 代码位置

`app/`（Flutter）：

- `lib/src/protocol/`：纯 Dart，以后 Windows、Linux 共用。`identity.dart`（§1，basic_utils 生成 P-256 自签名证书，id 为 DER 的 SHA-256）、`pairing.dart`（§4）、`connection.dart`（§3 与 §5：TLS 1.3、ALPN、核对手机 id、请求与回复按 id 对应、心跳、流头）、`race.dart`（§2 地址竞速）、`phone_link.dart`（配对记录、重连、跟随端口与局域网地址、`peer.forget`）、`streams.dart`（§6 通话音频、§7 本机回环端口）、`models.dart`、`store.dart`（Application Support 下的 `phones.json`）。帧是 `jsonEncode` 一个 Map、读回来用各模型的 `fromJson`。
- `lib/src/app/`：短信、电话、远程桌面三块的逻辑（通知、接管通话声音、`remote_desktop.dart` 的屏幕尺寸与缩放）。
- `lib/src/platform/`：原生通道（菜单栏、通知、钥匙串、麦克风与播放）与局域网发现（bonsoir 找 `_rungic-link._tcp`）。
- `lib/src/ui/`：页面与外壳（设计系统在仓库根的 `packages/rungic_ui`，见下面“界面：Rungic 设计系统”）。菜单栏下的小窗（380×560：手机状态、正在进行的通话、短信 / 电话 / 远程桌面入口、设置），点任何一项打开主窗口（1100×720，最小 360×560，见“响应式布局”：左侧栏是手机和这几页，设置在最下面）。窗口关掉后再点菜单栏回到小窗。
- `macos/Runner/RungicLinkNative.swift`（NSStatusItem、窗口）；通知、钥匙串（SecItem）和 `CallAudioEngine.swift`（AVAudioEngine 语音处理做回声消除，转成 24 kHz 单声道 s16le，每块 960 字节）在 Mac 和 iPhone 共用的 `app/packages/rungic_link_native` 里（见“电脑端：iPhone”）。语音处理只开在扬声器声音能传到的输入上：虚拟和聚合输入不开。2026-12-22 在 Mac mini 上实测，默认输入“UU远程虚拟音频设备”开了语音处理只出全零（对方听不到），关掉才有声音。通话卡片上有“回声消除”开关（Kevin 2026-12-22 定），默认按上面的规则，通话中可以切换，麦克风重开、通话不断。开着却连续 1.5 秒只出全零时开关自动关掉，每次通话最多一次。设置 › 调试 › 麦克风测试显示权限、输入设备、发出去的电平，可以录音回放；也可以用内置测试语音代替麦克风（`lib/src/app/audio_debug.dart`）。只在窗口打开时进 Dock（`LSUIElement`，打开时切到 regular）。
- 远程桌面用 [RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit)（`pubspec.yaml` 固定在 3ff8bf8；它来自 RemoteSurface 的 `packages/remote_surface_kit`，到 RemoteSurface 的提交 b580591 为止）的 `RdpSessionController` 与 `SessionView`。原生引擎在 RemoteSurface 的下一个提交 0298a85 上编：它只改了 Android 的画面位（Android 的插件、原生的 Android 部分和 `remote_surface_kit` 里 Android 的唤醒，见“电脑端：几台手机”的“远程桌面：每个会话一个画面”），Mac 和 iPhone 上和 b580591 一样。

### 构建与运行（Mac）

1. 在 RemoteSurface 的提交 0298a85 上运行 `native/build-macos.sh`（RemoteSurface 和这个原生引擎不公开），得到 `native/bridge/build/librdpbridge.dylib`（VideoToolbox H.264，手机上的 Host 只发 H.264）与 `runtime-libraries.txt`。
2. `RUNGIC_RDP_NATIVE=<RemoteSurface>/native/bridge/build tool/build-macos.sh`；Xcode 阶段 `macos/embed-rdp-engine.sh` 把这些库放进 `Contents/Frameworks`。不设这个变量也能构建，只是远程桌面和 Android 画面（连同它的文件面板和剪贴板）打不开。
3. 加 `DEVELOPER_ID='Developer ID Application: … (ZF6B5F34CY)'` 时用它和 hardened runtime 重签（先签内嵌库）；钥匙串要解锁，所以要在图形会话里跑，单纯 SSH 不行。没有公证。
4. 打开 `build/macos/Build/Products/Release/Rungic Link.app`。第一次会问本地网络和通知权限；身份写进登录钥匙串（服务 `com.rungic.link`，仅本机、不同步）。
5. App Store 版（TestFlight）：`tool/build-macos.sh archive <构建号> <目录>` 出签名的归档和 App Store Connect 包（`.pkg`），不上传。包名用 `com.kevinzhow.rungiclink`，和 iPhone 版是 App Store Connect 上的同一个应用，团队取 iPhone 工程的，自动签名，要图形会话里解锁的钥匙串。核对归档里的构建号和包名，设了 `RUNGIC_RDP_NATIVE` 时还核对引擎的每个库都在。别的构建照旧是 `com.rungic.link`（`macos/Runner/Configs/AppInfo.xcconfig` 的 `RUNGIC_LINK_BUNDLE_ID`），所以同一台 Mac 上 TestFlight 装的和自己编的各有各的容器（各自配对的手机）。

### 与协议的取舍、临时做法

- **发现**：局域网用 NSD/Bonjour，只收 `v=1` 且 `id` 为 16 位十六进制的广告，按 id 前缀对上已配对的手机。组网名或组网地址只能手填，第一版不读 VPN 的设备列表；填了就只走它，不和局域网地址竞速（§2）。
- **证书有效期**：证书库只写 UTCTime，电脑证书有效到 2049-12-31，不是 §1 说的 100 年。
- **远程桌面的尺寸与缩放**：Host 把请求里的缩放用到手机自己的屏幕上；RemoteSurfaceKit 的 `connect()` 和 `resize()` 都把 `desktopScale` 默认成 100，不传就会把手机上的界面缩得很小。客户端正好按 `desktop.session` 的 `width`、`height`、`scalePercent` 请求；回复里缺任何一个就不连接，告诉用户手机没有报告屏幕尺寸和缩放，不猜。客户端从不调 `resize()`：窗口大小只缩放画面。RDP 证书按 `certSha256` 固定，不一致时引擎拒绝连接。
- **电话**：网关的 `call.mute` 回 `unavailable`，界面上没有静音按钮。
- **配对确认**：手机上要有人确认：Agent 应用 设置 › 电脑 › 连接电脑（2026-12-23 起，见“手机上的配对页”；在 Rungic 的 main 上），或手机上的 `rungic-link pair`。

### 离线测试

`app/test/`，Linux 上 `flutter test` 可跑：配对数字用网关的固定向量（821944 等）、承诺、身份 id 与 TLS 对端看到的一致、帧与模型；测试里起 TLS 假网关测请求对应、ping/pong、90 秒断开、错的手机、流头、拒绝的流、配对的成功/拒绝/不在配对界面；重连、跟随新端口、填写的地址只走它（不连局域网广告、连不上就不在线）、局域网手机跟着广告走、旧记录只留配对时的地址、设置里换地址、冒充的手机被丢弃、移除；远程桌面总是带手机的尺寸和缩放、缺了就不连接；再和真实的 Python 网关（`test/fixtures/gateway.py`，平台桥与 CallDaemon 用契约替身）配对、读设备状态和短信、经 rl-rdp/1 传 300 KB。

```sh
cd app && flutter analyze && RUNGIC_SRC=<Rungic 检出> flutter test
```

### 实机验收（写时未做）

- 局域网：电脑上出现 G100，配对时两端数字一致，手机确认后菜单栏显示电量与“局域网”；关掉 Wi-Fi 后显示不在线（不自己换到组网），在设置里改成组网地址后经组网连上，菜单栏改为 VPN 组网。
- 短信：收一条真实短信时弹通知，在通知里回复；新短信发出。
- 电话：来电通知、在电脑上接听、接管声音后双方能听见且没有回声。
- 远程桌面：G100 上 Host 1.4.3，经 rl-rdp/1 打开，手机屏幕的缩放不变（300%），证书指纹对不上时拒绝。

## 通话延迟（2026-12-22）

用户在通话中反映：对着 Mac 说话，对方很久才听到（他先从电脑上听到对方手机麦克风收进去的自己的声音，再听到自己上行的声音）；下行感觉正常。目标：我们自己这一段（Mac 采集 → 手机 AudioTrack 输出）≤ 约 100 ms，长时间通话不增长。

### 链路与排队的地方

Mac 采集（AVAudioEngine，tap）→ 主线程切成 20 ms 块 → Dart → TLS/TCP（`rl-audio/1`）→ 网关 `relay()`（asyncio，64 KiB 读）→ unix socket（独立网络模式下再经 own-network.py 的中继，两段 socket）→ CallDaemon → AudioTrack（VOICE_COMMUNICATION + 显式 TELEPHONY 输出，即 INCALL_MUSIC）→ 基带。

改动前（读代码，未实测）：CallDaemon 读满 960 字节就阻塞地 `track.write`，消费速度就是实时；每一跳都只是转发，没有上限也不追赶。所以 Mac 一端的任何突发（采集一次交 100 ms、Wi-Fi 卡顿后一次到达的积压、时钟比手机快）都会停在上游的缓冲里（unix socket、网关 asyncio 缓冲（64 KiB 高水位，约 1.3 秒）、TCP 收发缓冲、Dart 的 IOSink 无上限），此后整通电话都晚这么多，再卡一次再加。两端的 TCP_NODELAY 早已设置（网关 `accept()` 的 `set_tcp_nodelay`，电脑 `connection.dart` 的 `tcpNoDelay`），不是 Nagle。

下行（手机 → 电脑）结构相同：电脑的 `AVAudioPlayerNode` 排队没有上限。

### 改动

- **手机（CallDaemon）**：socket 随到随读，进有界队列 `JitterBuffer`，另一个线程送 AudioTrack。上游任何一跳因此都不再积压。队列的规则：一个 1 秒窗口内的最低水位（持续排队）超过 40 ms 时，丢掉最旧的超出部分；任何时刻超过 160 ms 时立刻砍回 40 ms。自己会排空的突发（采集一次交 100 ms）不丢。丢弃按整样本，计数可查。AudioTrack 的缓冲用 `setBufferSizeInFrames` 申请 40 ms（框架会按混音器需要上调，实际值见诊断）。没有用 `PERFORMANCE_MODE_LOW_LATENCY`：它可能让 AudioPolicy 选到别的输出，要先在通话里核对路由和对方实际听到。
- **网关**：`relay()` 记两个方向的字节数；`rungic-link status` 的 `audio` 列出每路通话音频的字节数和此刻各处排队，每 30 秒和结束时记一行日志。字段：`upTcpUnread` 指电脑发来、内核里还没读的部分；`upBuffered` 指 asyncio 待写往手机的部分；`upSocketQueued` 指写进 unix socket、对方还没取走的部分（TIOCOUTQ，含缓冲开销，是上限）。`down*` 为反方向。
- **电脑**：下行在 `CallAudio` 里有同样的上限（`PlayoutBound`：持续排队超过 120 ms 或任何时刻超过 300 ms 时开始丢新来的声音，直到回到 120 ms；起初是 60/200 ms，实测播放器自己常排 100–140 ms，每 10–15 秒就砍一次，改高）。已交给播放器的声音收不回，所以丢新来的，之后的延迟和丢最旧的一样。奇数字节跨读取保持对齐。`audioPlay` 返回播放器里还在排队的字节（按 `.dataRendered` 计；`.dataPlayedBack` 会把输出管线自身的延迟也算进去，排队永远降不到目标，实测每几秒就砍一次）。通话中每秒在应用支持目录写一行 `call-audio.log`（JSON）。
- **采集**：Swift 记采集缓冲的帧数，以及缓冲第一个样本到达主线程时已过去多久（`captureAgeMs`）。Apple 文档写明 `installTap` 的缓冲为 100–400 ms，实测每块 4800 帧（48 kHz 下 100 ms），首样本到主线程时已过 140 ms。`defaults write ~/Library/Containers/com.rungic.link/Data/Library/Preferences/com.rungic.link captureNode sink` 改用 `AVAudioSinkNode`：实测每块 192 帧（4 ms），首样本到主线程时已过 44 ms。这只在“UU远程虚拟音频设备”、语音处理关的情况下验过；语音处理开（真麦克风）时没验，所以代码默认仍是 tap。

### 怎么量

- 手机：`rungic-link audio`（容器里、网关的用户）每秒一行，包括网关各路的字节数和排队，以及 CallDaemon 的 `audioDiagnostics`。`audioDiagnostics` 的字段：`readBytes` 从 socket 读到，`writtenBytes` 写进 AudioTrack，`socketQueuedBytes` socket 里还没读，`uplinkQueuedBytes`/`uplinkQueuedPeak`/`droppedBytes`/`drops` 有界队列，`trackQueuedFrames` 已写未播（`playedFrames` 之差），`trackBufferFrames`/`trackCapacityFrames`/`trackLatencyMs` AudioTrack 的缓冲和框架报的延迟，`uplinkPresentLagMs` 按 AudioTrack 时间戳算出的已写未出，`downlinkCaptureLagMs` 下行最新读到的样本采集于多久之前。
- 同一台手机上 `gateway.upBytes − phone.writtenBytes` 就是手机这边收下、还没进 AudioTrack 的字节，不需要对时。
- 电脑：`~/Library/Containers/<应用>/Data/Library/Application Support/<应用>/call-audio.log`。`sentBytes − 网关 upBytes` 是还在路上或电脑缓冲里的部分（两台机器的采样时刻不同，只作粗估）；`tcpUnsent`（SO_NWRITE）是电脑内核里还没确认的部分。

### 实测（2026-12-22，G100，Mac mini 经 VPN）

条件：Mac mini 经 VPN 连 G100（198.51.100.20 → 198.51.100.26），两台在两个不同的局域网里。ping 20 次：7 / 66 / 179 ms（最小 / 平均 / 最大，标准差 54）。网关用分支代码临时运行（有计数，有 TCP_NODELAY）；手机上装的网关是更早的版本，网关和 mesh 中继都没有 TCP_NODELAY。CallDaemon 用旧的（APK 2.47）或分支的 dex。上行是循环测试语音。电话共 5 通，都不超过 60 秒，见下表；第 1 通拨的是 10000，其余拨 10086（中国移动卡）。

| 通话（UTC） | 号码 / 卡 | 配置 | 用途 |
| --- | --- | --- | --- |
| 1：02:05–02:06 | 10000 / 中国电信 | 旧 CallDaemon，tap | 基线（这一通发了旧测试语音“转接人工…”，之后已换成中性语音） |
| 2：02:12–02:14 | 10086 / 中国移动 | 新 CallDaemon，tap | 改后 |
| 3：02:18–02:19 | 10086 / 中国移动 | 新 CallDaemon，sink | 改后 |
| 4：02:21–02:21 | 10086 / 中国移动 | 新 CallDaemon，sink，网关暂停 2 秒 | 卡顿 |
| 5：02:22–02:23 | 10086 / 中国移动 | 旧 CallDaemon，sink，网关暂停 2 秒 | 卡顿 |

上行逐跳（中位数）：

| 段 | 改前 | 改后 |
| --- | --- | --- |
| Mac 采集（缓冲首样本到主线程） | 140 ms（tap，每块 100 ms） | 44 ms（sink，每块 4 ms） |
| Mac 切块等待 | ≤ 20 ms | ≤ 20 ms |
| 网络单程 | 约 RTT/2，3–90 ms，抖动大 | 同左 |
| 手机：已收下、还没进 AudioTrack（socket / 中继 / 有界队列） | 219 ms（160–300，开局积下，整通不退） | 80 ms（0–110，网络抖动，不是常驻） |
| 手机：AudioTrack 已写未播 | 59 ms | 20 ms（缓冲 960 帧 = 40 ms，被接受） |
| 手机：AudioTrack 之下（INCALL_MUSIC 输出，HAL） | 同右（当时没量） | 135 ms（时间戳）；AudioFlinger 报这个输出线程写一次平均 128 ms（109–159） |
| 手机侧合计（含 HAL） | 约 400 ms | 约 210 ms |

卡顿（网关暂停 2 秒，模拟 Wi-Fi 卡住）：旧 CallDaemon 下，“已收下、没进 AudioTrack”从 0–60 ms 变成 1920–1980 ms，直到挂断都不退，就是用户说的越说越晚。新 CallDaemon 丢掉 2000 ms（13 次），队列马上回到 0–20 ms，只多了 1 次 underrun。卡顿后 AudioTrack 时间戳算出的出声延迟从 129–144 ms 变成 100–207 ms，不再增长；原因没查清。下行同一次卡顿，电脑端丢掉约 2.2 秒积压。

剩下的下限：INCALL_MUSIC 输出约 130 ms，在厂商 HAL 里，`PERFORMANCE_MODE_LOW_LATENCY` 减不了。VPN 跨两个局域网的抖动要靠约 80 ms 的队列吸收；两台机器在同一个局域网直连时应该会小，没量。端到端（Mac 嘴到对方耳朵）没量：G100 S 没插 SIM，不能当对端。

## 界面：Rungic 设计系统（2026-12-22）

电脑端的界面照 Rungic 自己的设计系统做（Rungic 的 `desktop/design/qml/Theme.qml` 与同目录的组件；Rungic docs/87、docs/102），去掉了原来的绿色主色，跟随系统的浅色 / 深色。

### 代码位置

设计系统是 Dart 包 `packages/rungic_ui`（Link 经 path 依赖引用）；下面前三项在这个包里，路径相对于包。

- `lib/src/rungic_theme.dart`：Theme.qml 的全部记号，一处：两套颜色、字号与行高、字重（400 / 500 / 600）、间距、圆角、控件高度、图标尺寸、状态（禁用透明度、按下后保留 150 ms 的 `tapShown`、焦点环宽 2 间隔 2）、动效时长与曲线，以及组件文件里的几何（开关、单选圈、通话控件等）。Link 自己加的都在文件里标着“Link:”，例如鼠标悬停色（在底色和按下色之间取一半；强调按钮向 `dim` 取 0.2）、侧栏宽 260、窗口宽度分档（见下面“响应式布局”）、字体覆盖（只给离屏渲染用）。
- `lib/rungic_ui.dart`、`lib/src/`：对照 QML 的组件，状态与 QML 一致（normal / pressed / disabled，加上 Mac 才有的 hover 与键盘焦点），轻点后按下色保留 150 ms：ListGroup / ListRow / ChoiceRow / ToggleRow / Toggle / RadioMark、NavItem、PrimaryButton / SecondaryButton / PillButton / IconButton / CircleButton、CallPanel / CallBar、SecretField 样式的输入框、Note、Progress、BusyRing、Wave、气泡、拨号盘。图标是 Rungic 的 33 个加上 Link 的 17 个（`tool/icons/*.svg`，`tool/make_icons.py` 生成 `icon_data.dart`），同一套 24 格、1.7 线宽。
- `test/rungic_theme_test.dart` 读 Rungic 的 `desktop/design/qml/Theme.qml`（`RUNGIC_SRC` 指向 Rungic 的检出，没设时跳过），逐项比对颜色、数字、字重和曲线，Theme.qml 改了这里就失败；还算了每种文字色在四种底色上的对比度。Link 的 `test/ui_literals_test.dart` 守住（Link 的 `lib/src/ui` 和包的 `lib/`）：主题文件以外不许 `Color(0x…)` / `Colors.`；主题和组件以外不许数字字号、带数字的 `EdgeInsets` / `SizedBox`。
- `test/screens_test.dart`：设 `RL_SHOTS`（输出目录）和 `RL_FONTS`（Noto Sans、Noto Sans CJK SC、Noto Sans Mono）时离屏渲染每个主界面和组件状态页（浅色、深色），平时跳过。

### Charcoal 表达不了的

charcoal-flutter 没有改。`rungicCharcoalPack` 只把颜色、间距、圆角交给 Charcoal（还在用的 Charcoal 部件只有 `CharcoalApp` 和远程桌面工具条的 `CharcoalTooltip`）；Link 的组件直接读 `RungicTokens`。对不上的地方：

- 间距：Charcoal 8 档（`xxs`…`xxxl`），Rungic 9 档；`spaceXxs`（2）没有位置，映射从 4 开始。
- 图标尺寸：Charcoal 4 档（`iconSm`…`iconXl`），Rungic 7 档（14、16、18、20、22、26、32）。
- 动效：Charcoal 是按用途分的 `fast` / `standard` / `overlay` / 路由进出，Rungic 是 quick 100 / brisk 150 / normal 200 / slide 250；“轻点后按下色保留 150 ms”是组件行为，不是一个时长，Charcoal 的部件里没有（在 charcoal_ui 源码里搜 `forcedState`、`tapShown`、`keepPressed` 都没有）。
- 组件：Rungic 的 ChoiceRow（整行是单选）、ToggleRow（整行是开关）、CallPanel / CallBar、强制状态（画廊用的 `forcedState`）在 Charcoal 里没有对应，所以组件都在 Link 里。
- 字体：Theme.qml 用系统字体；Mac 上是 SF / 苹方，不另外指定。

### 通话记录

协议里没有通话记录：`call.status` 只列正在进行的通话（§5.3），网关也不提供历史。电话页的“最近通话”是这台电脑自己记的：连着手机时看到的每通电话结束后记一条（号码、方向、开始时间、接通了多久；来电没接通算未接），存在 Application Support，每台手机一个 `recent-calls-<手机 id 前 16 位>.json`（12-23 前只有一台时是 `recent-calls.json`，升级时改名给那台），每台最多 100 条，移除那台手机时删掉（`lib/src/app/recent_calls.dart`）。手机自己的通话记录同步不过来，页面上写明了。

### 选卡

拨号盘下面是一行“用哪张卡”，值是现在选的卡，点开是 Rungic 的 ChoiceSheet（底部面板，标题、每张卡一行 ChoiceRow，选中后标记、稍后自己关上；点遮罩或 Esc 不选就关），和 Rungic 设置页“主题”那一行同一个做法。原来三行 ChoiceRow 直接摆在拨号盘下面，在默认窗口（内容 1100×720）里最后一行被固定在底部的“拨打”挡住一半（2026-12-22 Mac mini 实机截图）；一行加面板不管几张卡高度都不变。Link 的面板最宽 680、居中贴底，手机上是整屏宽。`test/layout_test.dart` 在 1100×720、1100×752、960×640 下检查电话页右栏和通话卡片的每一行、按钮、输入框都整个看得见（任何一层裁剪或滚动区挡住一点就失败）。

默认那一项在手机报了默认卡时（`device.status` 的 `sims`）写成“默认（中国移动）”；网关或 APK 还不报 `sims`、或手机设成每次询问时，写“手机的默认卡”（面板里注明按手机设置里选的卡）。电话页卡的名字来自 `call.status` 的 `accounts`。

### 短信从哪张卡来（2026-12-22）

Kevin 的会话里看不出短信是哪张卡收的，回复的卡默认是“手机的默认卡”，不是这个会话进来的那张。现在每条消息带 `subscription`（§5.2），网关从平台桥 `list` 的 `sub_id` 原样转过来；卡的名字来自 `device.status` 的 `sims`，网关不报 `sims` 时用 `call.status` 的 `accounts`（安卓用 subscription id 作电话账户的 id，G100 上 1 是中国电信、3 是中国移动）。

- 手机有不止一张卡时，收到的气泡在时间前写卡名（“中国移动 · 00:40”），会话列表每行的时间前也写；发出的气泡不写。只有一张卡时都不写。
- 回复默认用这个会话里最近一条收到的短信进来的那张卡（这张卡还在手机里时），否则用手机的默认卡；自己在“用哪张卡”里选过就按选的，换会话时重来。新短信默认手机的默认卡。
- 选卡和电话页一样是一行“用哪张卡”加 ChoiceSheet（标题“用哪张卡发”），不再是一排三个按钮。
- 手机一侧改了 `AndroidSmsBridge`（`list` 每条加 `subscription`）和 `AndroidTelephonyBridge`（`state` 加 `sims`：subscription、slot、卡名、运营商、是否默认短信卡和默认通话卡），要装新 APK 才有；网关 `backends.py` 的 `message()`、`device_status()`。测试：`gateway/tests/test_rungic_link.py`、`app/test/sms_sim_test.dart`。

### 短信的已读和联系人名字（2026-12-22）

Kevin 在 Mac 上打开会话后，列表上的未读圆点和侧栏的“31”一直不变；存过的联系人显示成号码；菜单栏小窗写的是“号码：短信全文”的开头。原因：电脑从不告诉手机“看过了”，手机一侧也没有能标已读的接口（107 当初定的就是不标）；平台桥的 `list` 不带名字；小窗自己拼了“号码：全文”，没有用会话列表的规则。

- **标已读**：电脑打开一个会话（`sms.list` 回来后），把其中显示出来的、收到的、未读的那几条的 id 发给 `sms.read`；手机的 root 后台把它们在短信库里设成已读（107 的 `read`），之后电脑立刻去掉这个会话的未读，再取一次 `sms.threads`，侧栏和菜单栏的数字跟着变。手机上的短信应用看到的是同一个已读标记。不用把 Rungic 设成默认短信应用：安卓的短信库只让 WRITE_SMS app-op 放行的身份写，Android 15 起 UID 0 一律放行（107 有依据）。手机没写进去时，电脑照旧算未读，在会话标题下说明：旧 APK 是“手机上的 Rungic 要更新后，才能把这里的短信标为已读”，安卓丢掉了写入是“没能在手机上标为已读：…”。不在电脑上另记一份“已读”：那样手机和别的电脑都不知道，换台电脑又全是未读。
- **名字**：平台桥 `list` 每条带 `contact`（安卓 PhoneLookup，每个号码一分钟内最多查一次），网关原样转，会话另带 `contact`。电脑的发件人规则第一条本来就是通讯录名字：有名字就用名字，号码放到会话标题下面。
- **同一套规则**：谁发的（`smsSender`）现在由 `SmsCenter.sender()` 给出，会话列表、会话标题、菜单栏小窗（`华为：验证码：175343…`）和新短信通知的标题都用它。
- 要装到手机上的：APK（`AndroidSmsBridge` 的 `read` 和 `contact`、`ContactNames`、`SystemProvider`）和网关（`backends.py`、`gateway.py`）。只换其中一边时：新网关配旧 APK，`sms.read` 回 `unavailable`、没有名字；旧网关配新电脑，`sms.read` 回 `invalid`（未知请求），电脑同样照旧算未读并说明。
- 测试：Rungic 的 `tools/tests/test_sms.py`（Java 的 id 校验与名字缓存）、`gateway/tests/test_rungic_link.py`（`contact` 的转发、`sms.read` 的校验与报错）、`app/test/sms_list_test.dart`（打开后发哪些 id、圆点与侧栏数字、手机不肯时的说明、小窗、联系人、通知标题）。手机上实际写已读、读通讯录还没验过。

### 悬停闪烁（2026-12-22）

Kevin 在侧栏上移动鼠标时看到闪。原因不在悬停状态本身（逐帧看，悬停只进出各一次，侧栏重建也不重启动画），而在颜色：控件没有填充时用的是透明黑 `0x00000000`，悬停填充在 100 ms 里从它渐变过去，`Color.lerp` 连颜色通道一起插值，中间是半透明的灰。浅色侧栏（247）上，“电话”一项在第 40 ms 是 187，比悬停色（240）深得多，离开时再来一遍；深色下也比侧栏底色更暗（27 → 22）。现在 `rungicClear(颜色)` 是那个颜色的透明版，渐变只改透明度（同一帧：浅色 242、深色 33）。所有用到它的控件（列表行、侧栏、会话行、文字按钮、圆形按钮、输入框边线、开关描边、通话条边线）一起改了。`test/hover_test.dart` 用鼠标逐帧（8 ms）检查侧栏两项每一帧都在侧栏底色和悬停色之间，浅色深色都测；旧代码两种都失败。

### 手机的名字

网关报的名字是配置里的 `name`，没配就是 `socket.gethostname()`（`gateway/rungic_link/gateway.py`，配对时和 `hello` 里都发这个）；网关不报机型。在手机的 Linux 容器里这是一串十六进制（Mac mini 上配对记录里就是这样一串 12 位十六进制，不是手机 id 的开头），旧版也原样显示。现在这种名字（8 到 64 位十六进制、`localhost`）和空名字都显示成“我的手机”；手机的编号和它报的原名只在 设置 › 高级 › 这台手机 里。

### 响应式布局（2026-12-22）

Kevin：“我们的界面要响应式”。界面按**窗口宽度**分三档，不按平台（`RungicWidth`，记号 `compactBelow` 600、`expandedFrom` 960 与 Rungic 记号放在一起，`packages/rungic_ui/lib/src/rungic_theme.dart`）：

- **宽**（≥ 960，Mac 主窗口打开时的样子）：侧栏、列表、详情三栏，和原来一样。
- **中**（600–959，平板、窄一点的窗口）：侧栏换成一列分区按钮（`RSectionTab`：图标在上、名字在下，当前的图标垫 fill2 圆角块，短信带未读数），列表和详情并排，列表占页面的 42%（240–320）。手机离线的提示和正在进行的通话条放在页面上下。
- **窄**（< 600，竖着拿的手机、拉窄的 Mac 窗口）：一次一栏，分区在底部一排同样的按钮（键盘弹起时收起）。短信列表点进会话，会话盖在列表上，标题左边“返回”或系统返回键回到列表；电话页右上角“拨号 / 最近通话”二选一；Android 屏的工具条横在画面下面（返回、主屏幕、最近任务、键盘在前，其余可横向滑动），按钮都是 44 的触控尺寸；文件面板盖在画面上。配对页在宽窗口里居中，不超过 440。

几页在三档里是同一组部件，拉宽拉窄时打开的会话、输入的号码都保留（页面栈用 GlobalKey 换位置）。Mac 主窗口的最小宽度从 960 改成 360（`RungicLinkNative.swift` 的 `mainMinSize`），拉窄就是手机上的样子。

平台只决定原生层有没有的东西（`lib/src/platform/capabilities.dart` 的 `LinkCapabilities`，只在 `main.dart` 读一次平台）：菜单栏和小窗（没有时直接打开短信页，状态交给原生层的常驻通知）、往窗口里拖文件、⌘ 键先给画面、“在 Finder 中显示”、触屏优先（点画面不弹键盘，工具条上有“键盘”）、句子里怎么称呼这台设备（“这台电脑”/“这台设备”）、配对时 `pair.begin` 的 `platform`。

测试：`test/responsive_test.dart`（每档有哪些栏、窄屏点进与返回、系统返回键、拉宽拉窄保留会话、电话两选一、底部分区按钮和未读数、有无菜单栏、措辞）；`test/android_screen_test.dart` 多一条横向工具条；`test/screens_test.dart` 的 `responsive` 组按 393×852、820×1000、1100×720 渲染短信、会话、电话、远程桌面、设置、配对，浅色深色各一套，另加 393×852 的 Android 措辞一套（共 48 张）。

### 边到边（2026-12-23）

Kevin：“edge to edge 兼容没做好”。Android 15 起，targetSdk 35 的应用一律画到状态栏、导航栏和挖孔下面（Android 16 起不能再退出；developer.android.com “Display content edge-to-edge”，Flutter “Default SystemUiMode edge-to-edge” 迁移说明），Link 的 targetSdk 是 Flutter 3.47.9 的默认值，所以在这样的手机上一直是边到边的，但界面没有按边到边排。模拟器（build-host，API 36，2026-12-23）上看到的：

- 底部分区栏的底色（side）停在安全区上沿，下面的手势条 / 三键导航栏一带是页面底色，两种颜色断开；横屏的中档布局里，分区按钮一列同样停在状态栏下沿和挖孔右边，左边和上边露出一条页面底色。
- 浅色外观加三键导航时，导航栏的三个键是白色的，画在近白的底色上几乎看不见（`dumpsys window` 只有 `LIGHT_STATUS_BARS`，没有 `LIGHT_NAVIGATION_BARS`）。
- 选卡的 ChoiceSheet 贴着屏幕底边排，最后一项有一半在三键导航栏下面。
- 软键盘、远程桌面页、配对页没有问题（键盘没有重复让位，远程桌面的标题、画面和键盘条都在安全区里）。
- 模拟器 API 34（2026-12-23）：应用没有边到边。导航栏是不透明的黑条（手势导航和三键导航都是），横屏时挖孔那一边是一条黑边，分区按钮一列停在状态栏下沿。

规则只写在一处，`REdgeFrame`（`packages/rungic_ui/lib/src/nav.dart`）：有自己底色的栏（底部分区栏、中档的分区按钮一列、宽档的侧栏）把底色铺到屏幕边上，压在系统栏和挖孔下面；栏里的按钮和页面内容留在安全区里；每一块先去掉别的块已经让过的边，再 `SafeArea`，页面里不会让两次；软键盘弹起时整块在键盘上面。外壳的配对页、菜单栏小窗、主窗口和远程桌面页都放在它里面；ChoiceSheet 的底色到底边，选项在 `SafeArea(top: false)` 里。Mac 上这些边都是 0，排出来和原来一样。iPhone 走同一条规则（灵动岛下的状态栏、底部的横条）。

系统栏的样式也只在一处：`RungicFrame` 的 `AnnotatedRegion<SystemUiOverlayStyle>`（`RungicFrame.systemBarsStyle`）——状态栏和导航栏透明，不加对比度遮罩（三键导航栏下面总是 REdgeFrame 画的记号底色，没有内容滚到它下面），图标浅色外观时深、深色外观时浅；iOS 只看 `statusBarBrightness`。

各平台一条规则、一个请求：`main.dart` 调 `RungicFrame.drawUnderSystemBars()`，在每个平台上都发 `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)`，并在应用每次回到前台（`AppLifecycleListener.onResume`）再发一次。iOS 和 Android 15 起本来就画到系统栏下面，这个请求对它们不改变什么；Mac 没有处理它的原生方法，`flutter/platform` 是 OptionalMethodChannel，调用直接返回。Android 10–14（minSdk 29）只有收到这个请求才边到边，而且请求要由正在显示的 Activity 接住：Link 的 Flutter 引擎在 `LinkApplication` 里随进程启动，`main` 跑的时候还没有 Activity，第一次请求没有人接（模拟器 API 34，2026-12-23：只在 `main` 里请求时，DecorView 的内容区是 0–2337，导航栏一带是黑的；改成回到前台再请求后是 0–2400，退出再打开也一样）。挖孔：Android 10–14 默认不让窗口进入横屏时短边上的挖孔，`styles.xml`（`values/`、`values-night/`）的 `LaunchTheme`、`NormalTheme` 加了 `android:windowLayoutInDisplayCutoutMode=shortEdges`，和 Android 15 起及 iOS 一样画进挖孔（这是原生层唯一的改动，没有动 MainActivity 和 AndroidManifest）。

远程桌面页不做沉浸式（不隐藏系统栏）：页面有自己的标题（返回）和键盘条，画面在安全区里，屏幕边上的滑动先给系统的返回 / 主屏幕手势，画面里的触点不会被系统抢走；底色画到屏幕边上。

测试：`test/edge_to_edge_test.dart` 给视图非零的 padding、viewPadding、viewInsets（竖屏三键导航、手势条、横屏挖孔加右侧导航栏、键盘、iPhone），查底色和按钮落在哪里、页面里看到的 padding 是 0、键盘不重复让位、ChoiceSheet 和远程桌面页、系统栏样式、启动时和回到前台时都请求边到边；Mac（全 0）的排法不变。改之前的代码跑这组测试（去掉最后一条，它调用的方法改前不存在）有 5 条失败（分区栏、横屏分区列、ChoiceSheet、iPhone、系统栏样式），4 条通过。

屏幕左右两边的系统返回手势（2026-12-23 改，Kevin 同意）：原来 RemoteSurface 原样复制的 `RdpTexturePlugin.applyEdgeGestureExclusion` 在应用一显示（`MainActivity.onFlutterUiDisplayed`）就把左右两边中间 200dp 从系统手势里排除，所以在任何页面从屏幕左边中段划都不会返回（模拟器 API 36 手势导航）。现在只在远程桌面页在屏幕上时排除：`DesktopPage` 出现时、应用回到前台时打开，页面被弹出时（`PopScope`，不等退出动画）、页面销毁时、应用退到后台时关掉，都经 `NativeBridge.pictureTakesEdges` 发 `edgeGestures`；Android 一侧是 `EdgeGestures`（放在 FlutterView 上，随视图尺寸更新，关掉时一并清掉 RdpTexturePlugin 放上的），区域和 RdpTexturePlugin 一样（`EdgeBands`，JVM 测试）。MainActivity 只删了启动时那一句。各平台发同一个请求，只有 Android 回应；iOS 和 Mac 上没有处理它的方法，调用被忽略。其他页面和 iOS 一样，从边上划就返回。RdpTexturePlugin 的副本没有改：它只在远程桌面的画面存在时（也就是这一页上）自己放排除区。模拟器上看过（2026-12-23，build-host，API 36 x86_64 手势导航，本地替身网关加 weston）：短信对话、设置页的手机列表从左边中段划都返回，`dumpsys window` 的 `mSystemGestureExclusion` 是空的；打开“手机的桌面”后是左右两块 360×525 像素（y 937–1462），从左边中段划不返回，SystemUI 记下这次手势被排除，画面里的光标停在手指抬起的地方；回到前台又放上，页面弹出后又是空的，从左边中段划又能返回。API 34 的模拟器在这台机器上开起来就一直“系统无响应”，没有看成，真机上没有看过。

远程桌面改成标签以后（同日，见“电脑端：几台手机”）：远程桌面不再是单独的一页，由 `DesktopSection` 决定。有一个标签的画面在屏幕上时打开；回到列表、切到别的分区、关掉标签、应用退到后台时关掉；在标签之间切换不变。只在状态变了时才发（`test/edge_to_edge_test.dart`）。合并后的这一版没有在模拟器上看过（未核）。

### 已知问题

- Theme.qml 声称文字色在四种底色上都达到 4.5:1，浅色的 `attention` 在 `fill2` 上只有 4.46:1（`test/rungic_theme_test.dart` 单独列出）。Link 没有把 attention 文字放在 fill2 上。


## 实现：Android 客户端（2026-12-22）

同一个 Flutter 应用（`app`），多一个 `android/` 原生层（Kotlin，包名 `com.rungic.link`，minSdk 29）。协议层、页面和 macOS 共用；原生层实现和 macOS 一样的通道：`rungic_link/native`（MethodChannel）、`rungic_link/microphone`（EventChannel）、`rungic_link/android`，方法名和参数照 `RungicLinkNative.swift`。手机和平板上（Android、iPhone）多一个 `audioSpeaker`（通话走扬声器还是听筒，电话页的“扬声器”开关）。

- **引擎与常驻**：FlutterEngine 放在 `LinkApplication` 里，Activity 只是它的窗口，关掉界面 Dart 和到手机的 TLS 连接照常。配对进行中和配对后 `LinkService` 是前台服务，常驻通知就是 Mac 菜单栏图标（标题是电量，正文是手机名、走的哪条路、网络）。为什么要前台服务：不然 Activity 退到后台后进程随时被杀，`call.state`、`sms.received` 收不到，来电和新短信也就没有通知。配对途中也要：Android 15 起没有前台服务的后台应用被断网、socket 被系统销毁（模拟器 API 36 上 `dumpsys netpolicy` 显示该 uid `blocked=APP_BACKGROUND`），人切去别的应用看数字时配对连接在 7 秒内就断了，回来只能重新发起（2026-12-22 Kevin 的 OPPO 连换四组数字就是这样）。Dart 的 `status` 在配对进行中按已配对发，通知正文是“正在配对…”；配对结束就收起。类型 `connectedDevice`（和另一台设备保持连接）；有通话在这台设备上时加 `phoneCall`，通话声音转到这台设备时再加 `microphone`，否则退到后台麦克风会被系统静音。被系统杀掉后重新拉起、开机自启，见下面“Android：系统通话与常驻”。
- **钥匙**：`keychain` 的值用 Android Keystore 里的 AES-256-GCM 密钥加密（值的名字作附加数据），密文存在应用私有的 SharedPreferences；`allowBackup=false`，不备份、不迁移。
- **通知**：渠道“短信”（高，每个会话一条，带“回复”输入框，在通知里回复走 `notificationAction reply`；见下面“Android：对话泡泡”）、“来电”（高，系统铃声，重复到接听、拒接或撤回）、“连接状态”（低，常驻）、“其他”。来电在允许全屏通知时用 `Notification.CallStyle`（系统的接听 / 拒接按钮）加全屏 Intent，锁屏时亮屏并显示电话页，通话结束后不再显示在锁屏上；不允许全屏时是带“接听 / 挂断”的普通高优先级通知。为什么用 CallStyle：模拟器（API 36）上普通通知形式的来电在通知栏里已有短信时被系统归进同一个自动分组并标成静音，不响铃（`dumpsys notification` 里 `flags=…|SILENT`，`originalFlags` 没有）；CallStyle 不被这样分组。通知的 Intent 带 `rungiclink://notification/…` 只为让 PendingIntent 各不相同，`flutter_deeplinking_enabled=false`，否则点通知时 Flutter 把它当路由推入、抛异常。
- **通话声音**：`AudioRecord`（`VOICE_COMMUNICATION`）加系统的 `AcousticEchoCanceler`、`NoiseSuppressor`、`AutomaticGainControl`（有就挂上），`AudioTrack`（`USAGE_VOICE_COMMUNICATION`），通话期间 `MODE_IN_COMMUNICATION`；上行 24 kHz 单声道 s16le，每 20 ms 一块 960 字节（`Chunker`，JVM 测试）。“回声消除”开关在 Android 上就是这三个效果器开不开（`enabled`）。扬声器用 `setCommunicationDevice`；通话登记在 Telecom 时（下面“Android：系统通话与常驻”）不设通话模式也不碰 `setCommunicationDevice`，路由交给 Telecom。
- **权限**（都在用到时才问）：`INTERNET`；`CHANGE_WIFI_MULTICAST_STATE`（局域网 NSD 发现，也是 Android 14 对 connectedDevice 前台服务要求的前提权限之一）；`RECORD_AUDIO`（第一次开始通话声音时问，拒绝时通话照常、上行是静音）；`MODIFY_AUDIO_SETTINGS`（通话模式、扬声器）；`POST_NOTIFICATIONS`（手机第一次上线时问）；`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_CONNECTED_DEVICE`、`FOREGROUND_SERVICE_MICROPHONE`、`FOREGROUND_SERVICE_PHONE_CALL`（上面的前台服务）；`USE_FULL_SCREEN_INTENT`（来电全屏）；`MANAGE_OWN_CALLS`（自管理通话登记给 Telecom）；`RECEIVE_BOOT_COMPLETED`（开机自启）。（2026-12-23 起不再要 `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`：有了 FCM，不再直接请求电池优化豁免，见下面“推送（FCM）”。）不要电话、短信、通讯录权限：短信和电话都在 Rungic 手机上，这台设备只显示。
- **远程桌面**：沿用 RemoteSurface 的 Android 做法，不另起构建。原生库用 RemoteSurface（不公开）在提交 0298a85（`pubspec.yaml` 的注释写明）上的 `native/build-android.sh` 按 ABI 编（FreeRDP 3.31.0、OpenSSL 3.5.0、OpenH264 2.6.0、Opus 1.5.2，NDK，API 29），`tool/build-android.sh` 从 `RUNGIC_RDP_NATIVE` 把每个 ABI 的 `librdpbridge.so` 等复制进 `jniLibs/` 并检查不为空；`RdpTexturePlugin.kt`（提交 0298a85）、`VideoTextures.kt`（提交 ef31d89）是 RemoteSurface 同名文件的原样副本（JNI 绑定在 `dev.kevinzhow.rdp_client` 包名上，所以包名不改）。每个会话有自己的画面位（纹理或 SurfaceView，`nativeDetachSurface` 带会话），所以几个远程桌面标签同时开着都在画；Activity 没了而引擎还在时，插件给那个会话发 `pictureLost`（见“电脑端：几台手机”的“远程桌面：每个会话一个画面”）。画面是 Flutter 下面的 SurfaceView，`remote_surface_kit` 在画面处清出一个洞；所以 Activity 透明，远程桌面页自己画底色，打开时 `RungicFrame` 不画窗口底色（`LinkCapabilities.videoBelow`，否则洞里是白的）。
- **手机的 Linux 桌面（触屏）**：`LinkCapabilities.touchFirst` 时手指就是光标（`PointerMode.touch`，点哪里点哪里，和在手机上一样），画面下面一条“键盘”按钮打开系统键盘（再点收起）。输入法提交的文字按 RDP Unicode 发，换行发回车键；退格、回车、方向键等按键发扫描码。输入法发来的按键没有扫描码，Flutter 在 Android 上把它们放在自己的 Android 平面（`0x11 << 32 | keyCode`），`AndroidKeyboard` 按 `logicalKey` 换回 USB 键再查扫描码（否则退格到不了手机）。
- **Android 上没有的**：菜单栏和小窗（应用直接打开短信页，状态在常驻通知里）、往窗口里拖文件、⌘ 键先给 Android 画面、Mac 主窗口的两种模式。都由 `LinkCapabilities` 决定，页面不读平台。
- **构建**：`RUNGIC_RDP_NATIVE=<RemoteSurface>/android/app/src/main/jniLibs tool/build-android.sh [arm64] [x64]`；release 包用 debug 密钥签名（只供测试）。

### 对真实 G100 看过的（2026-12-22，build-host 模拟器 API 36 x86_64）

截图和录像没有放进本仓库。

- 远程桌面有画面：G100 的 Plasma 桌面（GFX H.264，`c2.goldfish.h264.decoder`，`gfx`、`dec`、`presented` 计数一路涨）。手指点到 G100 的搜索框上（光标和 G100 自己的屏幕键盘出来）；“键盘”打开模拟器的系统键盘，按键打进 G100 的搜索框，退格删得掉（修了上面的扫描码之后）；转成横屏后画面按 G100 自己的竖屏尺寸重新摆放，G100 的分辨率不改。经 adb 转发和 VPN 两条路 RTT 约 2–4 秒，开画面和转屏后有几秒黑（`WATCHDOG: pictures reach the screen again after …`）。
- 之前在 Weston 上没有画面的原因：Weston 的 RDP 后端不发 GFX（推测，`gfx=0` 对 `gfx>0`），加上窗口底色盖住了画面的洞（22bcd93 已改）。
- 连接方式：设置里把地址改成 `198.51.100.26` 后，G100 网关日志记 `rl-ctl/1 from sdk_gphone64_x86_64 (127.0.0.1)`（组网进来的都显示 127.0.0.1；经 adb 转发的显示模拟器自己的地址）。在模拟器里用 iptables 挡住 198.51.100.26 后，90 秒心跳超时、再连超时，应用显示“手机不在线：…Connection timed out, host: 198.51.100.26…”和“重试”，期间没有连别的地址；放开后经组网重连。
- 配对途中切到后台（演示网关 `--confirm-after 45`，手机 45 秒后确认）：改之前按 Home 后 7 秒网关记这次配对结束（`finished … paired:false`），进程没有被冻结（`isFrozen=false`），netpolicy 显示该 uid `procState=LAST`、`effective=APP_BACKGROUND`。改之后（配对中开前台服务）：`procState=FGS`、`effective=NONE`，连接一直在；先切走、手机确认后回来点“一致”配上了，先点“一致”再切走也在后台配上了；回来时还是同一次配对（网关只出了一组数字）。

### 在模拟器上看过的（2026-12-22，build-host，API 36 x86_64，本地替身网关）

替身是 `test/fixtures/demo_gateway.py`：真的网关代码加一部假手机（短信、两张卡、来电、通话声音下行 440 Hz 并统计上行字节），控制口可发 `sms`、`ring`、`end`、`status`；远程桌面接到本机的 Weston 14 RDP。看过：启动、窄屏布局、按地址配对（两端 6 位数字一致）、短信列表 / 会话 / 返回、发短信、通知里回复、复制验证码（系统剪贴板预览是那串数字）、打开会话后未读数减少、新短信通知、拨号、去电和来电的通话声音双向有字节（24 kHz × 2 字节 = 每秒约 48 KB）、麦克风权限在用时才问、扬声器切换、来电通知接听 / 拒接、息屏时来电亮屏显示电话页、远程桌面的引擎加载、经 `rl-rdp/1` 连上并建出视频 Surface。

没有验证（要真手机或别的服务端）：Android 屏（要手机上的 scrcpy）；回声消除和降噪的实际效果（模拟器麦克风全是零，开关自动关掉）；局域网 NSD 发现（替身不广播）；有锁屏密码时的来电界面；arm64 包在真手机上；短信、电话对真实网关在 Android 客户端上。

## Android：系统通话与常驻（2026-12-23）

目标和 iPhone 一样：Link 的来电是系统认得的电话（Android 上对应 CallKit 的是 Telecom），配对后的连接在应用不在屏幕上、进程被杀、手机重启后都还在。推送（FCM）在同一天后来加上了，见下面“推送（FCM）”和 125 §13。

### 代码位置

- `android/.../CallPlan.kt`：纯逻辑（JVM 测试）。拿 Dart 发来的通话清单（和 iPhone 的 CallKit 同一个 `calls` 方法、同一份 `{calls: [{id, number, state, incoming, here}], online, seen}`）和上一次相比，得出对 Telecom 要做的步骤：`Ring`（新的响铃来电）、`Place`（这台设备拨出）、`TakeHere`（在别处接起、声音拿到这台设备）、`Answer`（声音转到这里了）、`Connected`（去电接通）、`Ended`（`MISSED`、`REMOTE`、`ELSEWHERE`、`LOCAL`）。接听后 5 秒内不算“在别处接听”（和 CallKit 一致）；被拒绝的通话不再登记。`Endpoints.pick` 选路由：扬声器开就是扬声器，关时蓝牙 > 有线耳机 > 听筒。
- `android/.../TelecomCalls.kt`：照步骤调 core-telecom（`androidx.core:core-telecom:1.1.0`）。`CallsManager.registerAppWithTelecom(CAPABILITY_BASELINE)`，每通 `addCall`（自管理、`SUPPORTS_SET_INACTIVE`、`isLogExcluded`：不进系统通话记录，手机自己有记录）。系统一侧的回调（接听、挂断、保持）翻成 `notificationAction` 的 `answer`、`hangup`、`release`、`takeOver` 发给 Dart，和 Mac 通知、iPhone CallKit 的按钮同一个入口。通话状态仍只在 Dart 的 `CallCenter` 里，Kotlin 不判断通话该怎样。
- `android/.../BackgroundCare.kt`：电池优化是否豁免、厂商自启动说明，打开电池优化设置页或应用信息；`LinkBoot`（开机、应用更新后的接收器）。
- `android/.../LinkService.kt`：`START_STICKY`、记住是否已配对（`kept`）、通话中的常驻通知（`CallStyle.forOngoingCall`，带“挂断”和计时）。
- Dart：`LinkCapabilities.android` 加 `systemCallUi`、`backgroundCare`；`lib/src/app/background_care.dart`（读豁免状态、打开设置页；不自己问）；`CallCenter` 多收 `release`（声音交回手机）和 `takeOver`（拿回来）；设置页“后台运行”一节。

### 电话：Telecom

依据：<https://developer.android.com/develop/connectivity/telecom/voip-app/telecom>（core-telecom、`MANAGE_OWN_CALLS`、`phoneCall` 前台服务类型、回调 5 秒内返回、来电须在 5 秒内发 CallStyle 通知、不要自己用 `setCommunicationDevice`）。

- **一条规则**：一通 Link 电话在 Telecom 里，当且仅当它在这台设备上响铃，或者它的声音在这台设备上（`here`）。在手机上接起、在别的电脑上接起、声音不在这里的通话不占系统的电话，不会挡住 SIM 卡来电，也不会让系统以为这台设备在通话。
- **来电**：先发 CallStyle 通知（原来的，接听 / 拒接 / 全屏），再 `addCall`。接听按钮先让 Telecom 接（`answer`），成功才把 `answer` 发给手机；Telecom 不让接（比如这台设备上已在打一通不能保持的电话）时这通 Link 来电在这里结束，通知说“没有接听：这台设备上正在通话……”，手机上照样在响。拒接、系统界面、耳机键的接听和挂断都回到同一处。
- **去电**、**在这台设备上**（把在别处接起的声音拿过来）：`addCall` 后直接 `setActive`。
- **SIM 卡电话打进来**（Link 通话中）：系统照常响 SIM 来电；接起时 Telecom 对 Link 通话调 `onSetInactive`。网关没有“保持”，所以 Link 停掉这台设备的通话声音、发 `release`，声音回到 Rungic 手机上，通话本身不挂断；这通电话随之退出 Telecom。SIM 通话结束后电话页上这通是“在手机上”，点“在这台设备上”拿回来（重新进 Telecom）。**这是一个取舍，要 Kevin 定**：另一种是直接挂掉 Link 通话。
- **Link 来电打进来**（SIM 通话中）：系统同时有两通；接起 Link 来电时系统保持 SIM 通话（模拟器上 SIM 通话 `ON_HOLD`）。
- **声音**：Telecom 管着通话时 `CallAudio` 不设 `MODE_IN_COMMUNICATION`、不用 `setCommunicationDevice`；电话页的“扬声器”走 `requestEndpointChange`（`Endpoints.pick`），没有 Telecom 通话时（麦克风测试）照旧。
- **前台服务**：Telecom 收下通话后给应用一个 `phoneCall` 前台服务委托（AOSP Telecom 的 `VoipCallMonitor`），后台也能开麦克风（模拟器上 launcher 在前台时用耳机键接听，`dumpsys audio` 里 `VOICE_COMMUNICATION not silenced`）；`LinkService` 通话时也以 `connectedDevice|phoneCall|microphone` 进前台，被拒绝时依次退到更少的类型。

### 常驻

依据：
- 前台服务类型与前提权限：<https://developer.android.com/develop/background-work/services/fgs/service-types>（`connectedDevice` 需要 `CHANGE_WIFI_MULTICAST_STATE` 等之一，`phoneCall` 需要 `MANAGE_OWN_CALLS`）。
- 后台启动前台服务的限制与例外：<https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start>（`BOOT_COMPLETED`、`MY_PACKAGE_REPLACED`、高优先级 FCM、“用户为应用关闭了电池优化”都可以从后台启动）。
- Android 15：<https://developer.android.com/about/versions/15/behavior-changes-15#fgs-boot-completed>，`BOOT_COMPLETED` 接收器不能启动 `phoneCall`、`microphone`、`dataSync` 等类型的前台服务，`connectedDevice` 可以。
- Doze：<https://developer.android.com/training/monitoring-device-state/doze-standby>（`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`；Google Play 对能用 FCM 的通话应用直接请求豁免列为不可接受，改用 `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`）。

做法（只用系统接口，没有保活技巧：不放无声音乐、不开一像素 Activity、不互相拉起）：
- `LinkService` 返回 `START_STICKY`：进程被杀后系统重新拉起服务；服务起来时先看“已配对”（配对中也算；Dart 的 `status` 变化时写进 SharedPreferences），没配对就停掉、不再拉起。FlutterEngine 在 `LinkApplication` 里，所以由服务或开机拉起的进程里 Dart 也跑，照常连手机。
- `LinkBoot` 收 `BOOT_COMPLETED`、`MY_PACKAGE_REPLACED`，已配对时启动服务（开机时没有通话，只以 `connectedDevice` 进前台，符合 Android 15 的规定）。
- 电池优化：应用不自己问（FCM 之前那版会在第一次连上手机时弹一次说明、打开系统对话框，加 FCM 时去掉了，见下面）。设置 › 后台运行 显示“已允许”或“去设置”，点了打开系统的电池优化设置页（`ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`），用户自己在那里选。
- 厂商自启动：ColorOS / OPPO（含 OnePlus、realme）、MIUI / HyperOS（Xiaomi、Redmi、POCO）、EMUI / 鸿蒙 / MagicOS（Huawei、Honor）在说明和设置里多一行“自启动”，写在应用信息的哪里打开，点了打开应用信息页。**这几段菜单名是按公开资料写的，没在这些手机上看过（未核）**；别的厂商不显示。

### 推送（FCM，2026-12-23）

细节在 125 §13；这里只写和上面结构的关系。

- **原生 `FirebaseMessagingService`，不用 FlutterFire**：Dart 的引擎在 `LinkApplication` 里，推送来了要在 Dart 之前、在高优先级 FCM 给的后台启动窗口里先 `LinkService.start(ctx, "push")`；FlutterFire 的后台处理在另一个 isolate 里，碰不到 `PhoneLink`。代码：`android/.../LinkPush.kt`（`LinkPush`、`LinkMessagingService`）、`PushSeal.kt`（解封，纯逻辑）。
- **和 iPhone 同一条 Dart 路**：令牌变了 → `pushChanged` → Dart 的 `PushRegistration` 读 `pushInfo`（`platform: android`、`fcmToken`、`topic`、`sealKey`）→ `push.register`（§5.5）。推送来的来电 → `pushWake` → Dart 马上连网关，和 iPhone 的 VoIP 唤醒同一段代码。
- **来电照 iPhone 的 CallKit 做法**：推送一到就在 Telecom 里响（号码来自加密载荷，没有就“来电”），连上后清单里有它就转正；10 秒没等到就结束，通知“连不上手机，这通来电没法在这里接”。在等的时候按的接听、挂断先记着，转正后发出（`CallPlan.pushed`、`expire`、`hold`）。
- **短信**：推送里的加密载荷解开后由应用自己发通知。只配了一台手机时并进那个会话的通知（下面“Android：对话泡泡”）；配了几台时推送不说是哪台，单独一条（标题是联系人名或号码，副标题号码，正文短信内容），和 iPhone 通知扩展显示一样。解不开时“新短信”。
- 数据消息、高优先级；不发通知消息（应用在后台时通知消息由系统直接显示，应用拿不到）。
- 去掉了直接请求电池优化豁免（`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` 和第一次连上时的说明）：依据上面 Doze 那条，能用 FCM 的应用直接请求豁免不被接受。设置页的入口留着，改成打开系统设置页。
- **没有 GMS 的手机**（国行多数）收不到 FCM，只能靠常驻连接；Kevin 的 OPPO 有 Google 服务（Kevin 说的，没核）。
- 被用户“强行停止”的应用收不到 FCM（系统规定，<https://developer.android.com/about/versions/android-3.1#launchcontrols>）。

### 在模拟器上看过的（2026-12-22 23:46–2026-12-23 00:00 UTC，build-host，API 34 google_apis x86_64，本地替身网关）

证据（截图与 `dumpsys`、logcat 的文本，文件名开头是 UTC 时间）没有放进本仓库，下面括号里是它们的文件名。替身网关 `test/fixtures/demo_gateway.py` 多了控制命令 `answer`（手机上接起）。

- 配对后弹一次后台说明（`234647Z-paired-prompt.png`），“以后再说”后不再弹（这是 FCM 之前那版，这个说明后来去掉了）。Telecom 里登记了应用的自管理账号；`LinkService` 前台类型 `0x10`（connectedDevice）、`stopIfKilled=false`。
- 应用在后台时来电：CallStyle 通知，Telecom 一通 `RINGING`、`self_mng`（`234711Z-ring-background.png`、`234715Z-telecom-ringing.txt`）。通知上接听：Telecom `ACTIVE`，前台类型 `0x94`（phoneCall|connectedDevice|microphone），替身网关上下行字节在涨；通知栏是“通话中 · Rungic Link”带挂断（`234727Z`、`234735Z`）。
- Link 通话中 `emu gsm call`：SIM 来电照常响（`234746Z`）；接起 SIM 后 Link 通话收到保持、退出 Telecom，网关上通话还在（state 4）、`audioEnded`，前台类型回到 `0x10`（`234757Z`、`234759Z-telecom-sim-answered.txt`）；SIM 挂断后电话页“在手机上”，点“在这台设备上”拿回，Telecom `ACTIVE`（`234822Z`、`234833Z-taken-back.png`）。通知栏挂断后网关和 Telecom 都清空（`234842Z`）。
- SIM 通话中 Link 来电：响（`234911Z`），接起后 Link `ACTIVE`、SIM `ON_HOLD`（`234925Z-telecom-link-answered-during-sim.txt`）。
- 耳机键（`KEYCODE_HEADSETHOOK`）接听：应用在前台（`234947Z`）、launcher 在前台（`235016Z`，`235021Z-audio-headset-bg.txt` 里麦克风没被静音）。
- 拒接、手机上接起（`ctl answer`）：Telecom 和通知都清掉。本机拨出：Telecom `ACTIVE`（`235419Z-dialled-here.png`、`235422Z-telecom-dialled.txt`）。
- 进程被杀：`kill -9` 后约 1 秒系统重启服务，`rl-service: start (restarted by Android), paired: true`，来电照响（第一次没有电池豁免，`235107Z-ring-after-kill.png`；第二次有豁免，`235847Z-logcat-kill.txt`、`235911Z-ring-after-kill-exempt.png`）。
- 重启：`adb reboot` 后 `LinkBoot` 拉起进程，`rl-service: start (boot), paired: true`，前台类型 `0x10`，来电照响（`235316Z-logcat-after-reboot.txt`、`235326Z-ring-after-reboot.png`）。开机广播在 `sys.boot_completed` 后约 30 秒才到（模拟器上看到的，系统决定）。
- 电池优化：设置 › 后台运行 “去允许”（`235438Z`）→ 系统对话框（`235448Z-battery-dialog.png`）→ “允许”后显示“已允许”，`deviceidle whitelist` 里有应用（`235626Z`、`235628Z`）。强制深度 Doze（`deviceidle force-idle`，屏幕关）中来电：Telecom `RINGING` 和通知都在（`235718Z-ring-in-deep-idle.png`、`235723Z-doze-ring.txt`）；那次应用的界面是熄屏前最上面的界面，不是“在后台”的情形。

### 没有验证

- 真实蓝牙耳机、有线耳机；听筒、扬声器、蓝牙之间切换（模拟器只有扬声器一条路由）。
- 锁屏（有密码）时 Telecom 加全屏来电界面；真实网关和 G100；arm64 包；API 35、36 模拟器（这次只跑了 API 34）。
- Telecom 不让接听时的那条路（模拟器上造不出来）；`addCall` 失败的路。
- 厂商自启动说明在 ColorOS、MIUI / HyperOS、EMUI 上的菜单名和效果；真机长时间 Doze、厂商省电策略下连接能撑多久。

### 检查

`android/app/src/test/kotlin/com/rungic/link/CallPlanTest.kt`（`gradlew :app:testDebugUnitTest`：CallPlan 的各步骤、Endpoints、自启动说明、是否常驻）；`test/android_calls_test.dart`（Android 的能力、SIM 保持后 `release` 再 `takeOver`、不自己问电池豁免、设置里的“后台运行”，Mac 上没有）。

## Android：对话泡泡（2026-12-26）

每个短信会话在 Android 上是一条通知；用户允许时，它同时是一个系统的消息气泡（Bubbles API）：圆形泡泡浮在别的应用上，点开是这一个会话，可以看和回复。用的是系统的气泡，不是自己画的悬浮窗，不要 `SYSTEM_ALERT_WINDOW`。依据：<https://developer.android.com/develop/ui/views/notifications/bubbles>、<https://developer.android.com/develop/ui/views/notifications/conversations>。

### 代码位置

- `android/.../Conversation.kt`：纯逻辑（JVM 测试）。会话是哪个（手机 id + 号码，`+86` 和空格不算；同一个号码在两台手机上是两个会话）、没读的短信怎么攒、什么时候算读过、圆图标上写什么、设置里显示什么状态。
- `android/.../Conversations.kt`：每个会话一条 `MessagingStyle` 通知，配一个长期的分享快捷方式（带 `Person`）和 `BubbleMetadata`；撤回、重发、从系统还留着的通知恢复。
- `android/.../Bubbles.kt`：泡泡的 Flutter 引擎（`Bubbles`）和窗口（`BubbleActivity`）。
- `lib/src/app/bubble_relay.dart`：应用一端 `BubbleHost`，泡泡一端 `RelayedLink`（一个 `PhoneLink`）。`lib/src/ui/bubble_page.dart`：泡泡里的页面，就是短信页的会话部分（`SmsPage(alone: true)`），没有另画界面。

### 泡泡用自己的引擎

应用只有一个 FlutterEngine，到手机的连接都在里面，它画在 MainActivity 的窗口里。一个引擎同时只能画一个窗口，泡泡却可以在 MainActivity 上面打开（分屏、折叠屏时也一样）：把引擎挪给泡泡，后面的 Link 就是空白。所以每个打开的泡泡有一个轻的引擎（`FlutterEngineGroup`，入口 `bubbleMain`），和主引擎共用代码和字体（<https://docs.flutter.dev/add-to-app/multiple-flutters>）。

泡泡的引擎没有连接，也读不到身份私钥。它问手机的每件事走通道 `rungic_link/bubble` 到主引擎，由那台手机唯一的一条连接发出；手机的状态和新短信反过来告诉它。因为转接在 `PhoneLink` 这一层，`SmsCenter` 和短信页一行不用分叉。

引擎不销毁，泡泡没了就留给下一个用：反复建、销毁引擎每次漏约 0.6–1.2 MB 原生内存（2026-12-25，build-host 模拟器）。留着的引擎不再持有上一个会话的内容。收起的泡泡，Android 16 只停下它的 Activity，不销毁，所以“正在看”按 Activity 是否可见算，不按它在不在。

### 行为

- **已读**：在泡泡里看过，手机上标已读，通知从通知栏消失，泡泡留着；下一条短信从新的一列开始。在 Link 里或手机上看过，通知和收起的泡泡一起撤掉（每次刷新会话列表后的 `readOnPhone`）。以前短信通知只在点它时消失。
- **回复**：通知上的“回复”和以前一样，推送来的短信现在也有。连接断着时按的回复最多等 15 秒（`SmsCenter.replyWait`），再不行发通知说没有发出；不会重发。
- **没有允许泡泡**（Android 16 默认不允许）、锁屏时、Android 11 以前：就是一条普通的会话通知，内容和按钮一样。
- **设置 › 后台运行 › 对话泡泡**：显示“已允许”“选定的会话”“去打开”或“系统里关着”，点了打开系统的气泡设置页。设备没有这个功能时没有这一行。
- **圆图标**：Link 里没有头像，画的是名字的第一个字，没有名字时是号码后四位；底色一台手机时是 Link 的深色，几台时是那台手机的颜色。角上的应用标由系统加。
- **来电**不进泡泡，通知不变。
- 泡泡不让应用活得更久，让连接一直在的是 `LinkService`。
- 早先试过的悬浮窗留下的渠道 `sms-overlay`、`call-overlay` 启动时删掉。

### 和 iPhone、电脑端不一样的地方

- 每个会话一条通知、对话泡泡、设置里那一行：只有 Android 有。系统决定：iOS 和 macOS 没有这样的气泡。iPhone 和电脑上仍是每条短信一条通知，看过以后也不自动撤。
- 泡泡外面的一圈（位置、大小、“管理”、“+”、第一次用时的两段说明）是系统画的，应用改不了。
- 长按桌面图标会列出最近的会话：系统把会话的快捷方式显示在那里。

### 已知限制

- 配了几台手机时，推送来的短信不进会话和泡泡（推送不说是哪台，见“电脑端：几台手机”的已知限制）。要改得在加密载荷里加上手机 id。
- 连接断着、应用又刚被系统重启时，点开泡泡看到的是“离线”和“正在读取…”，推送来的那条短信只在通知里。连上以后就有。

### 在模拟器上看过的（2026-12-26，build-host，API 36 x86_64，本地替身网关）

release 构建：没有允许时的普通通知；允许后一个、两个泡泡，浮在系统设置上；Link 开在后面时打开泡泡，后面的列表照常显示和更新；在泡泡里回复，网关收到；开着时来新短信；两台手机同一个号码是两个泡泡，回复各走各的；在 Link 里看过后泡泡撤掉；应用进程被杀后点泡泡，重新起来、读到会话、能发；锁屏上是普通通知；推送（假令牌，替身直接投递）一台和两台手机；深色。两个泡泡打开后进程的 PSS 从 95 MB 到 115 MB。新引擎的泡泡从点到画出 2.0–2.8 秒，留着的引擎 1.6 秒（模拟器，机器当时很忙；真机没有量过）。

API 30（同一天）：没有允许时是普通通知，允许后有泡泡、能打开；整个设备的气泡开关关掉时，设置里仍显示“去打开”（`areBubblesEnabled` 从 API 31 才有）。

没有看过：API 29；真机；厂商系统（ColorOS 等可能去掉或改了气泡）；分屏和折叠屏；带远程桌面引擎的构建（`MainActivity` 没有改动）。

### 检查

`ConversationTest.kt`（会话、攒短信、已读、图标、状态）；`test/bubble_test.dart`（两端的转接、泡泡里只有那个会话、发送、已读、收起、离线和重试、引擎再用）；`test/android_calls_test.dart`（设置那一行）。

## Android：通话没有声音（2026-12-23）

Play 内部测试 0.1.0 (3)（f56ad86f）在 OPPO Find N6 上：电话接通，没有声音。G100 网关的日志里两通都有 `rl-audio/1`，字节照常（12:03:04Z 那通 16.9 秒，下行 807360、上行 666240），所以声音到了 Link，没有播出来。

原因：流式 `AudioTrack` 要等写进的数据到了开始门限才开始播放，新建的 track 门限等于整个缓冲（`getStartThresholdInFrames`），`CallAudio.kt` 的缓冲是 1 秒；而 `PlayoutBound` 只让 300 ms 排队，超过就丢新来的声音，所以 track 里永远只有 7200 帧（300 ms），不到 24000 帧的门限，一直不开始。和 ColorOS 无关，每台 Android 都一样。12-22、12-23 在模拟器上看的“通话声音双向有字节”是网关上的字节，没有看播放头。

改法：`CallAudio.openTrack` 建好 track 后，Android 12 起 `setStartThresholdInFrames(2400)`（100 ms，CallDaemon 一次交 100 ms），更早的版本 `setBufferSizeInFrames(6000)`（250 ms，门限不超过缓冲大小）。门限写在 `Pure.kt` 的 `PlayStart`，`audioStats` 多一项 `playStartFrames`，麦克风测试的“播放”一行显示门限。

模拟器（build-host，API 36 x86_64，经 VPN 连真实 G100，G100 拨 X70）：

| 通话（UTC） | 包 | 收到字节 | 写进 track 的帧 | 播放头 | Dart 丢弃字节 |
| --- | --- | --- | --- | --- | --- |
| 12:41:56，19 秒 | f56ad86f（与 Play 同代码，x86_64） | 911040 | 7200 | 0 | 896640 |
| 12:46:59，23 秒 | 改后 | 862080（18 秒） | 551040 | 548801 | 0 |

改前 AudioFlinger 里这条 track `FrmCnt 24000`、`FrmRdy 7200`、状态 filling。改后那通 Link 开着“测试语音代替麦克风”，X70 上听到的下行每秒 RMS 约 1000–3300（循环的测试语音），X70 往通话里放的语音经 G100 采集、网关送到 Link。

## 第一次通话时问麦克风，声音 5 秒就断（2026-12-23）

Play 内部测试 0.1.0 (5)（3a65ead3）装在 moto g100 上，经 X70 的网关模式拨 10000（14:26:28Z 拨出，14:26:31Z 接通）。Link 弹出“是否允许 Rungic Link 打开麦克风？”，测试要求麦克风一直关着，没有回答。网关日志里 moto g100 的 `rl-audio/1` 在 14:26:33Z 打开，14:26:38Z 记 “ended by the phone”：5.003 秒，上行 0 字节，下行 239040 字节。

原因：`audioStart` 先问麦克风，回答之后才调 `CallAudio.start`（开播放器，再开麦克风或发静音）。问的时候没有播放器，`audioPlay` 写不进去，上行也一块没有。CallDaemon 读上行的超时是 5 秒（`CallDaemon.java` 的 `setSoTimeout(5000)`），一到就结束这通的声音。Dart 的 `capture` 也是等 `audioStart` 回答后才接 `rungic_link/microphone`，原生先发的块没人收。

改法（Android、Mac、iPhone 一样）：
- Android（`LinkNative.audioStart`）：权限还没给时，先 `start(microphone = false)`（播放器加静音上行），再问。允许后 `addMicrophone` 用麦克风顶替静音，然后才回答；拒绝时静音照发。
- Mac 和 iPhone（`RungicLinkCore.startAudio`）：权限没问过（`notDetermined`）时，先用静音开引擎（播放器照常放），再 `requestAccess`。允许后 `CallAudioEngine.addMicrophone` 带着麦克风把引擎重开一次（已经排着的手机声音丢掉，和切换回声消除一样），然后才回答；开不了麦克风就退回静音。已经允许、已经拒绝的，和以前一样直接开。
- 问的期间通话停了或换了一次（`session` 变了），就不开麦克风。
- `CallAudioEngine` 开到一半失败（装了 tap、开了语音处理之后引擎起不来）时，先收拾干净再报错，后面的静音不会带着半开的麦克风状态。
- Dart 的 `capture` 先接事件流，再调 `audioStart`。回答到达时，这次采集如果已经被新的换掉，就不再改 `started`。

检查：
- `test/audio_debug_test.dart` 的两条：回答前 5 秒的上行到了通话；晚到的回答不改新的采集。
- Mac mini（macOS 27.2.1，Xcode 27.3）：macOS release 构建、iOS 模拟器构建都过了（都没带远程桌面引擎），构建输出里这两个 Swift 文件没有警告；`test/audio_debug_test.dart` 19 条都过。
- 同一台 Mac 上，用一个临时的 Swift 小程序（没提交，编进真的 `CallAudioEngine.swift`）看过：
  - 不带麦克风开始后，引擎一起来就出静音（`start` 返回后 22–106 ms 出第一块），1 秒 51 块，每块 960 字节。
  - 期间 `play` 进去的 100 ms 下行，0.5 秒内放完。
  - 停了以后、换了一次以后，晚到的允许不开麦克风，也不再发块。
  - 这台 Mac mini 上 `AVAudioEngine.start` 本身要 0.1–2.5 秒。允许后引擎要重开一次，这段时间上行应该也停（推测，没开过麦克风）。

没有验证：
- 改后的包没有装到真机上，也没有再打一通。要再打一通，才看得到播放头在涨、上行有字节。
- Mac 和 iPhone 上没有真的弹过麦克风对话框，也没看过允许后麦克风接上、引擎重开那一下的空档有多长：要在图形会话里第一次问权限，再打一通才看得到。

## 电脑端：iPhone（2026-12-22）

同一个 Flutter 应用（`app/`）加 iOS 运行器，页面和 Mac、Android 共用、按窗口宽度排（宽度类见 `lib/src/ui/shell.dart`）。**第一阶段管应用在前台时**：配对、短信、电话（来电与通话界面交给 CallKit，声音转到 iPhone）、应用活着时的通知。应用到后台后不假装还连着：连接随系统挂起断开，回到前台再连。**第二阶段**（见 [125](125-rungic-link-push.md)）让后台的来电和短信经推送到达：来电是 VoIP 推送、报给 CallKit 后再连网关，短信是加密的提醒推送、由通知服务扩展解开显示。只在模拟器上跑过，**没在真机上试过**。

### 代码位置

- `app/packages/rungic_link_native/`：Mac 和 iPhone 共用的 Swift（Flutter 插件，`sharedDarwinSource`，Swift Package Manager）。`RungicLinkCore` 接 `rungic_link/native` 上两边相同的方法（`keychainRead/Write`、`notify/unnotify`、`audio*`、`micInfo`、`micRequestAccess`）和 `rungic_link/microphone` 事件通道；`Keychain`、`LinkNotifications`（UNUserNotificationCenter，短信可回复，来电可接听挂断）、`CallAudioEngine`（原 `macos/Runner/CallAudioEngine.swift` 搬来，CoreAudio 的设备绑定只在 macOS）、`AudioInputs`（只 macOS）、`AudioRoute`（只 iOS：AVAudioSession）。两个运行器各留自己的处理器，先问 `RungicLinkCore.handle`，再处理本平台的方法；通道名和参数与以前一样，Dart 不用分平台。
- `ios/Runner/RungicLinkNative.swift`：iPhone 的通道处理。菜单栏、窗口、拖放、按键捕获、在 Finder 中显示没有对应，回空（和 Android 一样）；`deviceName` 回 `UIDevice.current.name`（iOS 16 起没有专门授权时是机型名“iPhone”）。
- `ios/Runner/CallKitCalls.swift`：CallKit（也管推送来的、还没确认的来电，见 125 §6.3）。
- `ios/Runner/LinkPush.swift`（PushKit、APNs 令牌、前后台）、`ios/Shared/PushSeal.swift`（推送密钥与解密，应用和扩展共用）、`ios/NotificationService/`（通知服务扩展，bundle `com.kevinzhow.rungiclink.notificationservice`）：第二阶段的推送。
- `ios/Runner/AppDelegate.swift`、`SceneDelegate.swift`：Flutter 引擎在 `AppDelegate` 里显式建（VoIP 推送在没有窗口场景时拉起应用，Dart 也得跑），场景只放 `FlutterViewController(engine:)`；没有 storyboard 入口。
- Dart：`LinkCapabilities.ios`（`lib/src/platform/capabilities.dart`：没有菜单栏、拖放、按键捕获、文件管理器，触屏优先，`systemCallUi`，`pushes`）；`CallCenter(systemCallUi: true)` 时响铃的来电不发通知，改由 `SystemCalls` 经 `NativeBridge.reportCalls`（方法 `calls`）报给 CallKit（见“电脑端：几台手机”）；`lib/src/app/push_registration.dart` 每次连上发 `push.register`（§5.5），前后台发 `push.away`，VoIP 推送后马上连网关。

### 电话：CallKit

- Flutter 每次通话变化都发 `calls`：`{calls: [{id, number, state, incoming, here}], online, seen}`，只含未结束的通话，`here` 是声音在这台设备上（或已要求接管）的通话；`online` 是此刻连着手机，`seen` 是这份清单回应的是第几次 VoIP 推送之后的请求（推送来的来电只在这之后的清单里没有时才结束，125 §6.3）。
- 原生一侧按这份清单对 CallKit：新的响铃来电 `reportNewIncomingCall`；本机发起或接管声音的去电走 `CXStartCallAction`，接通时 `reportOutgoingCall(connectedAt:)`；手机上已经没有的通话以 `remoteEnded` 结束，在手机上接了、声音不在这里的以 `answeredElsewhere` 结束（接听后 5 秒内不算）。
- CallKit 上的按钮回到 Flutter 时和 Mac 通知的按钮同一个方法：`notificationAction`，`action` 为 `answer`、`hangup` 或 `dtmf`（键在 `text`），`info.call` 是通话 id；Flutter 照旧调 `call.answer`、`call.hangup`、`call.dtmf`。静音和保持在 CallKit 里拒绝（网关没有静音，见上文“电话”）。被拒绝或已结束的通话不再报给 CallKit，以免系统结束后又报一遍、再挂一遍。
- 声音：CallKit 管音频会话的激活。接管声音时引擎先等 `didActivate`（最多 3 秒，超时自己 `setActive`），没有 CallKit 通话时（麦克风测试）自己激活。会话类别 `playAndRecord`，模式 `voiceChat`（系统的回声消除），允许蓝牙免提。电话页的“扬声器”（`audioSpeaker`）用 `overrideOutputAudioPort`，每次开始通话声音时回到听筒。

### 权限与配置（`ios/Runner/Info.plist`）

- `NSLocalNetworkUsageDescription` 与 `NSBonjourServices: _rungic-link._tcp`：局域网里找手机（§2）。
- `NSMicrophoneUsageDescription`：通话声音转到 iPhone 时用麦克风。
- `UIBackgroundModes: audio, remote-notification, voip`：CallKit 要求 `voip`（没有它 callservicesd 拒绝建立 CallKit 来源，模拟器日志 `hasVoIPBackgroundMode=0`），PushKit 也靠它；`audio` 是为了通话中切到后台时声音不断（没在真机上验证）；`remote-notification` 是第二阶段的推送。
- `AppIdentifierPrefix`（团队前缀，构建时展开，钥匙串共享组用）和 `RLPushEnvironment`（构建设置 `RL_PUSH_ENVIRONMENT`：Debug 为 `sandbox`，Release、Profile 为 `production`）。
- 钥匙串：服务 `com.rungic.link`，在 iOS 上加 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`（开机解锁过一次后可读，不进备份、不迁到别的设备）。
- 推送的密钥存在钥匙串访问组 `<团队>.com.kevinzhow.rungiclink.shared`（服务 `com.kevinzhow.rungiclink.push`），应用和通知服务扩展共用；应用的第一个访问组仍是自己的 app id，上面的身份私钥不受影响。
- Bundle id `com.kevinzhow.rungiclink`，团队 ZF6B5F34CY，自动签名。授权文件 `ios/Runner/Runner.entitlements`：`aps-environment`、两个钥匙串访问组；扩展 `ios/NotificationService/NotificationService.entitlements`：共享访问组。扩展的 App ID 和描述文件由 Xcode 自动签名（`-allowProvisioningUpdates`）在开发者后台建好，App ID 上的推送能力构建 1 时已开着（见 125 §10.3）。

### 远程桌面与 Android 画面

RemoteSurfaceKit 的 RDP 引擎有了 iOS 版本。`pubspec.yaml` 固定公开的 [RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit) 的一个提交，它来自 RemoteSurface 的 `packages/remote_surface_kit`（到 RemoteSurface 分支 `alice/remote-surface-ios` 的提交 b580591）；它载入的原生引擎不公开，由 RemoteSurface 的 `native/build-ios.sh` 编出（在 0298a85 上编，它是 b580591 的下一个提交，只改了 Android 的画面位）。手机的桌面和 Android 画面（[124](https://github.com/kevinzhow/Rungic/blob/main/docs/124-android-screen.md)）在 iPhone 上和别的客户端走同一条路：`desktop.session`、`rl-rdp/1` 上的本机端口、RemoteSurfaceKit 的会话与画面。

- **引擎怎么进应用**：RemoteSurface 的 `native/build-ios.sh` 在 Apple Silicon 的 Mac 上把 FreeRDP 3.31（静态，H.264）、FFmpeg 7.1.5（只有 H.264 解码）、OpenSSL、Opus、共用的 Swift 库和 bridge 编成两片（真机 arm64、模拟器 arm64），每个库包成一个 xcframework，`runtime-frameworks.txt` 列出它们（现在 9 个）。`RUNGIC_RDP_NATIVE` 指到那个目录（`native/ios/xcframeworks`），Xcode 的构建阶段 `ios/embed-rdp-engine.sh` 把当前 SDK 的那一片复制进 `Runner.app/Frameworks` 并用应用的身份签名；Dart 运行时从 `Frameworks/rdpbridge.framework/rdpbridge` 打开引擎，Runner 不链接它。没设 `RUNGIC_RDP_NATIVE` 时应用照常构建，打开桌面时页面说“远程桌面引擎没有打包进这个应用”。
- **构建**：`tool/build-ios.sh simulator` 出模拟器应用；`tool/build-ios.sh archive <构建号> <目录>` 出签名的归档和 App Store Connect 包（自动签名，要图形会话里解锁的钥匙串，不上传）。两者都核对引擎的每个 framework 在应用里且不是空文件。
- **画面**是 Flutter 自己画面里的纹理（`videoBelow: false`，和 Mac 一样，窗口底色不清空）。`Info.plist` 开了 `FLTEnableFlutterGPU`：桌面走 RemoteSurfaceKit 的共享合成器，H.264 由 VideoToolbox 解成 IOSurface，直接登记为 Flutter 纹理，不过 CPU；没开 Flutter GPU 的应用会退到兼容纹理（FreeRDP 经 FFmpeg 解码，多一次整帧复制）。
- **操作**：`touchFirst`，和 Android 客户端同一套——手机的桌面上手指就是指针（直接点按），键盘从画面下方的条打开，文字走 RDP Unicode；Android 画面带返回、主屏幕等按键条。
- **最低 iOS 18**：共用的 Swift 库用了 Synchronization（`Mutex`、`Atomic`），iOS 18 才有；framework 声明 18.0，而 App Store 不接受内嵌 framework 要求的系统比应用新，所以 `IPHONEOS_DEPLOYMENT_TARGET` 从 15.0 提到 18.0（iOS 15–17 的设备装不了这个应用）。
- **模拟器**没有硬件 H.264 解码器：引擎在模拟器上用 VideoToolbox 的软件解码，真机要求硬件解码（真机上没验证）。只支持 arm64 模拟器（`EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`）。

### 模拟器上看到的限制（iOS 27.3 模拟器，Xcode 27）

- 模拟器没有来电界面应用：CallKit 接受了来电，约 0.2 秒后 callservicesd 以 `disconnect reason: 55` 结束它（日志里打不开 `facetime://?launchForIncomingCall=1`，找不到 `com.apple.facetime`），去电同样。CallKit 的界面和按钮只能在真机上看。
- 模拟器的输入是 0 Hz：`AVAudioEngine` 的输入格式无效，打开语音处理或装采集点都会抛 ObjC 异常让应用崩溃。现在先检查输入格式，无效时按“没有麦克风”处理（上行发静音，`reason: noDevice`），下行照常播放。
- 通知权限的系统提示框 simctl 授不了、Flutter 点不到；第一阶段的截图里一直在，第二阶段的证据脚本用一个不提交的 XCUITest 在 SpringBoard 上点“允许”。
- iOS 27.3 模拟器（Apple 芯片的 Mac）拿得到真的 APNs sandbox 令牌（提醒和 PushKit 都有），经真中继推来的通知会调起通知服务扩展；`xcrun simctl push` 的模拟推送能显示，但**不**调起通知服务扩展。
- `flutter test` 跑完集成测试会卸载应用，推送都得在测试进行中发。

### 检查

`test/capabilities_test.dart`（iPhone 的能力；来电走 CallKit 不发通知，CallKit 的接听、按键、挂断到手机；Mac 上照旧是通知）；`test/push_registration_test.dart`（第二阶段：连上就登记、没有令牌或授权不登记、前后台、VoIP 推送后马上连）；网关一侧 `gateway/tests/test_rungic_link_push.py`。模拟器上的整段（真网关 + 契约替身，配对、短信、来电报给 CallKit、经 `rl-audio/1` 的声音、远程桌面页）是不提交的集成测试，证据没有放进本仓库；第二阶段经真中继和 APNs sandbox 推到模拟器的结果见 125 §11。

远程桌面和 Android 画面（2026-12-22，iOS 27.3 模拟器 iPhone 17，Mac mini，对真实 G100 的网关 `198.51.100.26:47390`，经 VPN）：按地址配对（两边都是 348 419），打开“手机的桌面”有画面，经“键盘”条输入的文字到了手机（设置的搜索框里出现 `abc`、`rungic`），直接点按点中了搜索框里的清除按钮，两指拖动把列表滚下去又滚回来；切到“Android”有画面和按键条，单指拖动滚动手机上的列表。画面走共享合成器，解码器在模拟器上是 VideoToolbox 的软件解码。同样是不提交的集成测试（一个从文件读命令的小循环），证据没有放进本仓库。两点要知道：模拟器上通知权限的提示框答不了，它先于 Flutter 的第一帧出现时应用整屏空白，所以取证的构建没有请求通知权限（一行，未提交）；调试构建里点“键盘”条会触发 Charcoal 提示气泡的断言并盖上红色错误页（发行构建没有这些断言，没有在发行构建上看过）。`test/responsive_test.dart` 覆盖 iPhone 上桌面页不清空窗口底色。

### 实机验收（未做）

- CallKit 的来电界面、锁屏上接听、按键、挂断；CallKit 激活的音频会话里真实麦克风的采集和语音处理，对方听得到、没有回声。
- 局域网发现（本地网络权限提示后找到 G100）；通知的回复、接听、挂断。
- 应用切到后台、锁屏时连接断开，回到前台后重连。
- 远程桌面与 Android 画面：真机上的硬件 H.264 解码和画面、帧率与延迟、系统输入法（中文、表情）经“键盘”条输入、横竖屏旋转后的画面、会话开着时切到后台再回来、Android 画面的按键条和文件面板。
- 第二阶段（125 §12）：TestFlight 构建（production 环境）的推送登记和送达；锁屏时 VoIP 推送拉起应用、CallKit 来电界面、接听后连网关和通话声音；10 秒连不上时的“失败”和本地通知；被系统杀掉的应用被 VoIP 推送冷启动；锁屏时通知服务扩展解开短信。

## 手机上的配对页（2026-12-23）

Kevin（12-22）：手机上要有配对页面，不能再靠人在终端里跑 `rungic-link pair` 答 y/n；电脑上的提示也不能写死某一台手机的页面名（“也可能是别的手机，所以应该是配对页面”）。界面照 12-22 给 Kevin 看过的样稿（Rungic 的分支 `alice/rl-pair-mock`）。

手机一侧（Agent 应用的 `LinkPairPage.qml`、`LinkComputerPage.qml`，语音服务的 `Link*`，`tools/tests/test_link_pair_page.py` 和 `test_voice_agent_service.py` 里的 `Link*` 测试）在 Rungic 的 main 上。本仓库里是网关一侧：`gateway/rungic_link/pairing_page.py` 和网关的控制 socket。

### 在哪里、怎么用

- **Agent 应用 设置 › 电脑 › 连接电脑**（Plasma 一侧，`agent/assistant/app/qml/LinkPairPage.qml`），一行的值是已连接电脑的台数。打开这一页就是允许电脑配对，离开（返回、或点进某台电脑的页面）就不再允许；应用退出或崩溃时语音服务也收起配对（跟着它在会话总线上的名字）。
- Rungic Link 没开时，打开这一页先 `systemctl --user enable --now rungic-link.service`（打开并设为开机启动：配好的电脑以后要连得上），最多等 15 秒控制 socket 出现；页面说一句“原来是关着的，现在已经打开”。起不来时说原因（systemctl 的输出）和“重试”。只看台数（设置页那一行、`LinkPeers`）不会启动服务，服务没开时从 `peers.json` 读。
- 等待时：怎么从电脑上发起（“在电脑上打开 Rungic Link，在「连接手机」里选「名字」”）、这台手机的名字（与电脑端 `phoneName()` 同一规则：容器的十六进制主机名显示为“我的手机”）、手机地址（安卓当前网络的 IPv4，来自平台桥 `status`；只在网关不止听回环时给，即独立网络；共享网络时局域网连不上，不给）、已连接的电脑。
- 电脑发起后：电脑名、6 位数字、可勾选的能力（都默认勾，2026-12-29 起包括 Android 画面，124 §3），“一致”/“不一致”。手机先点“一致”时显示“等电脑确认”。结束时分别说明：配上了（能用什么）、数字不一致、2 分钟没人确认、电脑那边取消或断开。同一台电脑重新发起时旧的数字撤下、等新的那组。
- 已连接的电脑：在线（有控制连接且不是后台的 iPhone）或上次连接的时间、允许什么；点进去（`LinkComputerPage.qml`）开关单项能力（网关的 `grant`，关掉一项立刻断开这台电脑的连接）或“移除这台电脑”（先在页内问“移除这台电脑？”并说明后果，按“移除”才发 `forget`，“取消”回到原页；Kevin 2026-12-23）。网关拒绝时开关回到实际状态并显示原因。
- 终端里已有 `rungic-link pair` 在等时，页面不抢（网关回 `busy`），说“另一个配对正在进行”；反过来页面开着时命令行也得到 `busy`。

### 链路（复用，不另起协议）

QML → `AgentClient.request("Link…")`（应用已有的 D-Bus 客户端）→ 语音服务 `Service.link_call`（`rungic_voice_agent.py`：`LinkPeers`、`LinkOpen`、`LinkAnswer`、`LinkClose`、`LinkForget`、`LinkGrant`；事件经已有的 `Event` 信号，`type: link-pairing`）→ `gateway/rungic_link/pairing_page.py` → 网关控制 socket 上已有的 `status`、`peers`、`pair`、`confirm`、`forget`、`grant`（`cli.Control`，与命令行同一个客户端）→ 网关的 `ControlConfirmer`、配对占用（`pairing_claim/release`）、锁定计数照旧。

- 语音服务从 `/usr/lib/rungic-link`（rungic-agent-screen 包装的）载入 `rungic_link.pairing_page`；没装时页面说“没有安装 Rungic Link”，装的是没有这个模块的旧包时说“需要更新”。没有给 rungic-voice-agent 加包依赖。
- 协议改动（都向后兼容）：控制事件 `failed` 多一个 `reason`（`rejected` 手机点了不一致、`timeout`、`left` 电脑取消或断开、`superseded`；`pairing.ENDINGS`，`Confirmer.finished(request, paired, reason)`），命令行不看它；控制 socket 的 `peers` 每项多 `online`。`not_pairing` 的英文 message 改成 “the phone's pairing page is not open”。

### 电脑端

- 手机不在配对模式（`not_pairing`）时说“手机没有打开配对页面，请在手机上打开后再试。”；配对页上的提示改成“先在手机上打开配对页面，再在这里选这台手机。”，网关模式（§10）以后是“在这里选这台手机，两边会显示同一串数字。用网关模式的手机会自己弹出来；其他手机先在手机上打开配对页面。”（`lib/src/ui/pair_page.dart` 的 `pairingProblem`）。macOS、Android、iOS 共用。
- 样稿里的手机菜单（切换手机、“添加手机”，新配对不顶掉旧手机）12-23 先做成切换，同日改成联合工作台，见“电脑端：几台手机”。

### 离线测试

- `tools/tests/test_link_pair_page.py`（应用真实 QML，替身只有 AgentClient）：设置页那一行和台数、等待页内容、请求页的数字与默认勾选、“一致”只发勾着的能力、配上后的说明、“不一致”/超时/电脑离开/被顶替/`gone`、别人占着配对与网关停了、离开页面和点进电脑页时收起配对、电脑页开关能力（被拒时回到实际状态）与移除（先确认，取消不发）。`python3 tools/tests/test_link_pair_page.py shots`（设 `RL_SHOTS`、`RL_FONTS`）按 360×800×3 渲染 11 个状态的浅色、深色。
- `gateway/tests/test_rungic_link.py`：页面经真实网关（TLS、控制 socket）打开服务（替身 systemctl 启动网关）并配对、能力取舍、`online`、离开后 `pairing:false`；`failed` 的三种 `reason`；命令行占着时页面得到 `busy`、网关停了页面收到 `closed`；服务起不来时说原因且不会一直等；列表、`grant`、`forget`；名字规则与 Dart 的一致；只在独立网络时给 IPv4 地址。
- `tools/tests/test_voice_agent_service.py`：`Link*` 的分派、没装/旧包、失败以 `{"error": …}` 回到页面。
- `app/test/pair_page_test.dart`：`not_pairing` 的说法不含“连接电脑”，配对页提示。

### 实机（未做）

都没有在手机上跑过：手机上打开服务与 `enable`、应用退出时收起配对、真实电脑经页面配对、在线状态、平台桥给的地址。

## 电脑端：几台手机（2026-12-23）

2026-12-23 定：电脑上能配几台手机，现在就做；配对页照旧只在手机上有。第一版是“切换手机”，一次看一台，像切换账号；维护者看过后定为联合工作台：几台手机的东西一起看，不是单独切换。之后按联合工作台出了样稿（13 个状态，宽窗口和手机宽度），定下：同一个号码在两台手机上是两个会话（分开），远程桌面在每个平台都用标签，以及下面三条默认。没有必要的平台差异不做，必要的先经维护者同意。

### 决定：几台同时连着

配对过的每台手机都一直连着，每台一条控制连接，各按这台自己选的路（§2 的规则对每台单独成立，不会因为另一台而换路、换地址）。

为什么：来电和短信是手机推过来的（§5 的 `call.state`、`sms.received`）。只连一台，另一台的来电在这台设备上就不会响。iOS 和 Android 有推送兜底（docs/125，Android 的 FCM 见 125 §13），Mac 没有。代价是每台一条 TLS 连接和 30 秒一次的 ping。

推翻这个决定要看到的：几台手机同时连着时，网关或手机一方出问题（例如电量、连接数），并且有别的办法让另一台的来电照样响。

### 联合工作台

没有“正在看的那台”。每一页都同时是所有手机的：

- 短信：所有手机的会话合在一个列表里，按时间排。每行带手机标记（色点和名字，`RPhoneMark`）。上面一排筛选（`RFilterPill`：全部、每台一个），只有一台时不显示。
- 同一个号码在两台手机上是两个会话（定的是“分开”）。会话按（手机，号码）认。
- 会话里“从 G100 回复”一行写回复从哪台发；那台有几张卡时可以换卡。回复只从会话所在的那台发。
- 电话：所有手机的最近通话合在一起，每行带手机标记，有自己的筛选。“回拨”用打进来或打出去的那台（“用 Pixel 9 回拨 …”）。
- 进行中的通话：每台的都列出来，写是哪台；通话条写手机名，接听到那台。
- 远程桌面：列表按手机分组；打开的桌面是上面一排标签（`RDesktopTab`：手机色点、“手机 · 屏幕”、×）。几个可以同时开，来自不同手机也行，都一直连着、都在画；“回到列表”不断开，只有标签的 × 断开。
- 设置：“手机”一组列出每台（色点、名字、状态），点进去是这台的页面：状态、连接方式、允许使用的、颜色、移除、高级（端口、id、换地址）。下面“添加手机”。
- 侧栏顶部是每台手机一行（色点、名字、电量与网络，离线时“重试”）。只有一台时页面和以前一样，不出现标记、筛选和“从哪台发”。

### 三条默认（2026-12-23）

- 新短信、拨号先用这台：已经和这个号码有会话（或通话）的那台，几台都有时用最近的；没有时用上次用的那台；再没有时用第一台在线的。离线的手机不会是默认。卡用这台上次用的，否则用手机设的默认卡（`defaultPhoneSim`，`lib/src/ui/phone_look.dart`）。“从 X 发 / 用 X 打”一行点开可以换，离线的那台灰着不能选。
- 短信和电话的筛选各记各的，重启后还在。上次用的手机也是短信、电话各记一个。
- 手机颜色自动给（按顺序给第一种没人用的：靛蓝、洋红、紫、青蓝、石板蓝），在设置里可以换。不用绿、红、琥珀（在线、危险、等待已经用了它们），并且总和名字一起出现，不只靠颜色认。色值在 `rungic_theme.dart` 和 `Theme.qml` 里同一份，深浅两套，对四种底色的对比度都不低于 4:1。

### 离线的那台

- 它的会话和最近通话照样列着（上次读到的），标记是空心点。
- 打开它的会话时上面写“Pixel 9 离线：这里是上次读到的短信。连上后才能回复。”，带“重试”；输入框不能用。
- 窄窗口时每台离线的手机在页面上面各有一条提示。

### 怎么存

- `phones.json`：`phones` 是配对过的手机，按配对顺序；另有 `version: 2`、`colors`（id → 颜色）、`last`（`sms`、`calls` 各一个：手机 id 和卡）、`filters`（`sms`、`calls` 各一个手机 id）、`legacy`（见下面“旧通知”）（`lib/src/protocol/store.dart`、`lib/src/app/phones.dart` 的 `_Meta`）。
- 只配过一台的旧文件（只有 `phones`）：原样接过，地址、路线、能力都不变，不重新配对。`recent-calls.json` 改名为这台的 `recent-calls-<id 前 16 位>.json`。记下 `legacy` = 这台。
- 57cb8211 那一版的文件（有 `active`）：每台原样接过；`active` 那台记成短信和电话的“上次用的”。`active` 不再写。
- 旧版本读新文件只取第一条，降级后仍能用第一台。
- 每个 `PhoneLink` 只看见自己那一条记录（`_Slot`）。写文件一次一个（`_Book`）。

### 每台手机分开的

每台手机都有自己的 `PhoneSession`（`lib/src/app/phones.dart`）：

- `PhoneLink`；
- `SmsCenter`；
- `CallCenter`，包括它自己的最近通话文件；
- iOS 和 Android 的 `PushRegistration`：每台网关各注册一次（这台设备只有一个身份，推送密钥也只有一个，各台网关拿到的是同一个）。推送不带手机，所以收到推送（iOS 的 VoIP、Android 的 FCM）时每台都重新连、重新要通话列表。

几台时通知写是哪台手机，一台时和以前一样：

- 来电通知：“来电 · Pixel 9”。
- 短信通知：“京东 · Pixel 9”。
- Android 常驻通知和 Mac 菜单栏：一台时和以前一样（电量；提示写名字和状态）；几台时标题“1/2 台在线”，提示里每台一段“名字 · 状态”（`presenceStatus`，`lib/src/ui/shell.dart`）。

### 来电

- 每台的来电都响。Mac 用 Dart 发的通知；Android 走 Telecom，通知由 `TelecomCalls.kt` 发；iOS 走 CallKit。这是系统定的差异（Android 的来电界面只能经 Telecom，iOS 只能经 CallKit），界面和交互一样。
- 几台时三处都写手机名。Android 和 iOS 用 `calls` 报告里的 `phone` 字段（`CallPlan.Call.phone`，`CallKitCalls.update(number:phone:)`）。
- 接听、挂断、按键都按通话 id 回到那台手机（`SystemCalls.resolve`）。
- 通话 id 一般就是手机自己的 id。另一台以前用过同一个 id 时，加前缀 `<手机 id 前 8 位>:`。这样一台手机时和以前完全一样，推送（iOS、Android）里的 id 也能和列表对上。
- 系统通话界面拿到的是所有手机的通话合在一起的一份列表（`SystemCalls.report`）。
  - `online`：至少一台在线，并且有通话的手机都在线。
  - `seen`：每台手机都在这次推送之后重新列过通话。
- 这台设备上同一时间只有一通电话的声音。接管一台的通话时，另一台的通话声音还给它的手机（`SystemCalls.claimAudio`）。

### 短信通知

- 通知 id 和按钮都带手机 id，“回复”从收到短信的那台发出。点通知打开那个会话。Android 上每台手机的每个会话一条通知（“Android：对话泡泡”）。
- 旧通知（升级前留下、不带手机的按钮）：只有旧文件里那一台（`legacy`）接，并且只在它还配对着时。别的情况下（57cb8211 那一版的文件、`legacy` 那台已移除）看不出是哪台收到的，就不发，第一台发一条通知说“短信没有发出：这条通知来自旧版本，看不出是哪台手机收到的。请在 Rungic Link 里打开会话回复。”。理由：只配过一台的版本发的通知一定是那一台的；57cb8211 那一版的通知不带手机，猜哪台都可能发错号码，宁可不发（`Unmarked`，`lib/src/app/sms_center.dart`）。

### 远程桌面：每个会话一个画面

- 几个桌面标签同时开着时都在画，切过去不用重连。
- macOS、iOS 本来每个会话一个纹理。Android 原来整个引擎只有一个画面位（`RdpTexturePlugin` 一个 SurfaceView/纹理，`librdpbridge.so` 一个 attachment），开第二个就把第一个的销毁了。现在每个会话一个（RemoteSurface `alice/rs-per-session-surface` 0298a85：`RdpTexturePlugin` 按会话存，`nativeDetachSurface(owner, session)`，原生按会话存 attachment）。
- 没在看的标签保留会话，SessionView 不挂上（`IndexedStack` 里 `shown` 为 false），回来时重新挂上画面。
- Android 上 Activity 没了而引擎（缓存的）还在时，那个会话的 SurfaceView 跟着没了；插件发 `pictureLost`，0298a85 的 `remote_surface_kit` 在下次显示时重新要画面。这只是引擎细节，界面一样。
- `pubspec.yaml` 固定的 RemoteSurfaceKit 3ff8bf8 还没有 0298a85 的 Dart 一侧（它的 `lib/src/session.dart` 按会话分发 Android 的唤醒，收到 `pictureLost` 后重新要画面）。3ff8bf8 里每个 `RdpSessionController` 各装一个唤醒处理：最后装的那个收到所有唤醒，关掉任何一个就都收不到，`pictureLost` 没人处理。这对几个标签同时开着、Activity 重建后有什么可见的影响，没有在 Android 上看过（推测：别的标签的状态变化要等慢速轮询才看到，重建后那个标签的画面要重新打开才回来）。RemoteSurfaceKit 有了 0298a85 的 Dart 一侧后，把 `pubspec.yaml` 改到那个提交。

### 添加手机

- 配对页放在页面的位置，宽窗口时在侧栏旁边。标题是“添加手机”，有“取消”。
- 已经配对的手机在局域网列表里写“已添加”，不能再点。
- 配好后新手机加入，给它一种颜色，原来的手机照常连着。同一台手机再配对一次，原地更新。

### 一台主机上有几台手机（2026-12-29）

一台网关的电脑可以带几台手机：每台手机一个网关实例，各有自己的证书和端口。Link 用 `info` 的 `phones` 知道有哪几台（`lib/src/protocol/pairing.dart` 的 `phonesAt`，`lib/src/ui/pair_page.dart` 的 `_connect`）。

- 填的地址没带端口：先问 `info`。
  - 没有 `phones`（只有一台手机、手机上的网关、旧网关）：和以前一样，配对页面不变，只多一次 `info`。
  - 只有一台：直接和它配对，用它的端口；它可以不是回答的那台。
  - 几台：列出来，标题是「<填的主机> 上的手机」，每台一行。没连着网关的灰着，写「没连着网关」；已经配对的写「已添加」；都不能点。同名的几台在名字下面写地址和端口。
- 填的地址带端口，或在局域网里找到的手机：就是那台，不问，也不列。
- 列表只是提示：选中的那台按它的端口去连，证书必须是列表里的 `phoneId`，不是就是 `wrong_phone`，什么都不发，说“连上的不是同一台手机，没有配对。”。
- 点“不一致”“取消”或没配上，回到列表；左上角的返回（和系统的返回）回到填地址。
- 选中的那台按“填写的地址”存，带它的端口（默认端口 47390 不写），重启后还是连它。
- 几台同名的手机在一台主机上时，名字后面写主机和端口（`Phones.nameOf`）；不在一台主机上时照旧只写主机。
- 所有平台一样。

### 移除

- 在那台手机的设置页“移除这台手机…”（先确认），只移除这一台，并告诉它忘掉这台电脑；其它手机照常连着。它的颜色、筛选、上次用的一起清掉，最近通话文件删除。
- 最后一台移除后回到配对页。

### 已知限制

推送（iOS 的 VoIP、Android 的 FCM）不说是哪台手机：载荷里只有手机自己的通话 id 和加密的号码（125 §7、§13.3）。因此：

- 推送报给 CallKit 或 Telecom、后来列表里没有的来电，要等所有手机都重新列过才算结束。某台一直连不上时，要等 10 秒超时。
- Android 上推送来的短信单独一条通知，不并进会话（只配了一台时并进去）。
- 推送来的来电在列表到之前不写手机名；列表里有了它（转正）时补上：iOS 改 CallKit 的名字（`CallKitCalls.confirm`），Android 改来电通知的标题为“来电 · 手机名”（`CallPlan.Step.Confirmed.phone`；Telecom 里登记的名字不改，自管理通话 Telecom 本身不显示）。

### 检查

- `test/phones_test.dart`：
  - 只配过一台的旧文件、57cb8211 的文件（有 `active`）都原样接过，不重新配对，各按自己的路连；
  - 颜色按顺序给、不用绿红琥珀、设置里换了记住；筛选、上次用的各记各的，重启后还在；
  - 移除一台（它的颜色、筛选、上次用的跟着清掉）、移除最后一台；
  - 每台来电在系统通话列表和 Mac 通知里写手机名，同 id 的两通分开，接听只到那台；接管一台的声音时另一台的还回去；通话条写手机名；
  - 短信通知写手机名，回复从那台发；旧通知只归旧文件那一台，别的情况不发并说明；
  - 设置里的手机列表、手机页、换颜色、添加手机在 macOS、Android、iOS 三种能力下一样。
- `test/workspace_test.dart`：合并列表和顺序、筛选；同号两会话，回复从会话那台发；新短信和拨号的默认（有会话的那台、上次用的、离线的不当默认、离线的灰着）；离线那台的提示和重试；回拨用通话的那台；两台的桌面同时开成标签、切换、回到列表不断开、× 只关自己的；状态写每台。
- `test/host_phones_test.dart`：真实的配对页，经真实 TLS 连 127.0.0.1 上的几台手机替身：没有列表、只有一台（也可以是另一台）、几台、已添加、没连着、选中的端口上是别的证书、带端口的地址和局域网里的手机不问列表、同名、回到列表和返回、存下的端口重启后还在。`test/gateway_interop_test.dart`：两个真实网关，没有 `phones` 时是空的，选中的那台按证书认。
- `test/host_phones_shots_test.dart`：列表的渲染，宽窗口和手机宽度、浅色和深色、200% 字号（设了 `RL_SHOTS`、`RL_FONTS` 才跑）。
- `CallPlanTest.theListNamesThePhoneOnlyWhenSeveralArePaired`。
- `test/workspace_shots_test.dart`：样稿的 01–13 状态由应用本身渲染，宽窗口和手机宽度、浅色和深色（设了 `RL_SHOTS`、`RL_FONTS` 才跑）。
- 本篇没有记联合工作台这一版在模拟器或真机上的检查：没写明验过的，不能据本篇宣称可用。
- iOS 的 `CallKitCalls.swift` 改动在 2026-12-23 的 iOS 构建里编译过；几台手机时的 CallKit 界面没有在 iOS 上看过（模拟器上 CallKit 不显示来电界面，见“电脑端：iPhone”）。
