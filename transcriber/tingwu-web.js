// 听悟网页版转写引擎（tingwu-web）。
// 由 小望听听 --transcribe 通过 `ego-browser nodejs < 本文件` 运行，运行前在最前面拼上一行：
//   const JOB = {...};
// JOB 字段：
//   op            "check"（检查能否转写，可顺便签到） | "transcribe"
//   signIn        op=check 时，登录正常后是否做每日签到
//   folderName    听悟里的专用文件夹名
//   audio         要上传的音频路径（op=transcribe）
//   showName      听悟里显示的名字
//   roleSplitNum  2=2人对话，0=多人讨论
//   transId       上次已拿到的记录 ID（续传时有，跳过上传）
//   progressPath  拿到 transId 后立即写到这个文件，防止重复上传
//   outPath       结果 JSON 写到这里
//   waitSeconds   最多等多少秒转写完成
// 最后一行输出 `RESULT {json}`。error.kind 取值：needLogin / browser / network / timeout / failed。
//
// 只用用户已登录的 ego 浏览器会话发请求（page.fetch 带页面 Cookie），不读、不存 Cookie 和密码。
// 不改听悟里已有的文件和文件夹：只在 folderName 文件夹里新建记录。

const fs = await import("node:fs/promises");
const crypto = await import("node:crypto");
const https = await import("node:https");

const ORIGIN = "https://tingwu.aliyun.com";
const TIMEOUT = JOB.op === "check" ? 25000 : 60000;   // 检查条件要快出结果
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class EngineError extends Error {
  constructor(kind, message) { super(message); this.kind = kind; }
}

let task = null;
let page = null;

async function openPage() {
  const NAME = "小望听听转写";
  try {
    // 上次转写被中途停掉时，空间会留在浏览器里，要接着用。按名字查，不靠报错文字判断重名。
    const left = (await listTaskSpaces()).some((s) => s.name === NAME && s.ownership === "agent");
    task = left ? await useTaskSpace(NAME) : await createTaskSpace(NAME);
  } catch (e) {
    throw new EngineError("browser", "连不上 ego 浏览器：" + (e?.message || e));
  }
  // 用任务空间自带的 p1。另开的标签在后台，会被浏览器节流，请求经常超时。
  page = task.page("p1");
  // 只要同源页面来带 Cookie 发请求。打开一个 JSON 接口地址，不加载听悟首页那套很重的前端。
  // 打不开一定是网络问题，不是没登录：没登录时这个地址照样返回 JSON。
  for (let i = 1; ; i++) {
    try { await page.goto(ORIGIN + "/api/tingwu/account/info?c=web", { timeout: 20000 }); break; } catch (e) {
      if (i >= 2) throw new EngineError("network", "打不开阿里通义听悟：" + (e?.message || e));
    }
  }
}

// 只读或可重复的请求：网络类错误最多试 4 次。会新建东西的请求（generatePutLink、addDir）传 tries=1。
async function api(path, body, tries = 4) {
  for (let i = 1; ; i++) {
    try { return await apiOnce(path, body); } catch (e) {
      if (e.kind !== "network" || i >= tries) throw e;
      await sleep(3000 * i);
    }
  }
}

async function apiOnce(path, body) {
  const url = ORIGIN + "/api" + path + (path.includes("?") ? "&" : "?") + "c=web";
  let r;
  try {
    r = await page.fetch(url, body === undefined ? { timeout: TIMEOUT } : {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
      timeout: TIMEOUT,
    });
  } catch (e) {
    throw new EngineError("network", "请求失败 " + path + "：" + (e?.message || e));
  }
  if (r.status === 401) throw new EngineError("needLogin", "阿里通义听悟未登录（HTTP 401）");
  if (!r.ok) throw new EngineError("network", "HTTP " + r.status + " " + path);
  let j;
  try { j = typeof r.body === "string" ? JSON.parse(r.body) : r.body; } catch {
    // 没登录时听悟返回的是 JSON（CMN.NotLogin）。拿到网页多半是酒店、公司网络的认证页。
    throw new EngineError("network", "返回的不是阿里通义听悟的数据，可能被网络认证页拦截");
  }
  if (j?.code !== "0") {
    const msg = String(j?.message || "");
    if (/NotLogin/i.test(String(j?.code)) || /^not login/i.test(msg) || /未登录|请登录|登录已?(失效|过期)/.test(msg)) {
      throw new EngineError("needLogin", "阿里通义听悟未登录：" + msg);
    }
    throw new EngineError("failed", path + " 返回 code=" + j?.code + " " + msg);
  }
  return j.data;
}

async function checkLogin() {
  const info = await api("/tingwu/account/info", undefined, JOB.op === "check" ? 2 : 4);
  if (!info?.userId) throw new EngineError("needLogin", "阿里通义听悟未登录（account/info 没有 userId）");
  return info.userId;
}

async function signIn() {
  const d = await api("/subscription/equity/gainEquity", { equityType: "daily_sign_in", equityCode: "every_day" });
  return { alreadyGained: !!d?.isAlreadyGain, raw: d };
}

async function ensureFolder(name) {
  const list = await api("/directory/request?getDirList", { action: "getDirList", version: "1.0", returnDetails: true });
  const walk = (arr) => { for (const d of arr || []) { if (d.dirName === name) return d; const c = walk(d.children); if (c) return c; } return null; };
  let dir = walk(list);
  if (dir) return dir.dirId;
  const after = await api("/directory/request?addDir", { action: "addDir", version: "1.0", dirName: name, parentDirId: -1, returnNewList: 1 }, 1).catch(() => null);
  dir = walk(Array.isArray(after) ? after : after?.dirList || after?.list);
  if (!dir) {
    const again = await api("/directory/request?getDirList", { action: "getDirList", version: "1.0", returnDetails: true });
    dir = walk(again);
  }
  if (!dir) throw new EngineError("failed", "建不了阿里通义听悟文件夹「" + name + "」");
  return dir.dirId;
}

// 同名记录已在专用文件夹里（上次上传后崩溃、没来得及记下 transId）：直接用它，不再上传。
async function findExisting(dirId, showName) {
  const d = await api("/trans/request?getTransList", {
    action: "getTransList", version: "1.0", userId: "",
    filter: { status: [0, 1, 2, 3, 4], fileTypes: [], beginTime: "", mediaType: "", endTime: "", showName, read: "", dirId, lang: "", shareUserId: "", client: "" },
    preview: 0, pageNo: 1, pageSize: 50,
  });
  const list = d?.list || d?.data || (Array.isArray(d) ? d : []);
  // status 4 是「上传没完成」的空记录，不能用；转写失败的也不能用。
  const hit = list.find((t) => (t.tag?.showName ?? t.showName) === showName && t.status !== 4 && !isFailed(t));
  return hit?.transId || null;
}

function ossPut(sts, filePath, size) {
  return new Promise(async (resolve, reject) => {
    const host = sts.bucket + "." + new URL(sts.endpoint).host;
    const date = new Date().toUTCString();
    const ctype = "audio/x-m4a";
    const resource = "/" + sts.bucket + "/" + sts.fileKey;
    const toSign = "PUT\n\n" + ctype + "\n" + date + "\nx-oss-security-token:" + sts.securityToken + "\n" + resource;
    const sig = crypto.createHmac("sha1", sts.accessKeySecret).update(toSign).digest("base64");
    const fh = await fs.open(filePath, "r");
    const req = https.request({
      host, method: "PUT", path: "/" + sts.fileKey.split("/").map(encodeURIComponent).join("/"),
      headers: {
        Date: date, "Content-Type": ctype, "Content-Length": size,
        "x-oss-security-token": sts.securityToken,
        Authorization: "OSS " + sts.accessKeyId + ":" + sig,
      },
      timeout: 120000,
    }, (res) => {
      let b = ""; res.on("data", (c) => (b += c));
      res.on("end", () => { fh.close(); res.statusCode === 200 ? resolve() : reject(new EngineError("network", "OSS 上传失败 HTTP " + res.statusCode + " " + b.slice(0, 300))); });
    });
    req.on("timeout", () => req.destroy(new Error("OSS 上传超时")));
    req.on("error", (e) => { fh.close(); reject(new EngineError("network", "OSS 上传出错：" + e.message)); });
    fh.createReadStream().pipe(req);
  });
}

async function upload(dirId) {
  const st = await fs.stat(JOB.audio);
  const ext = JOB.audio.split(".").pop().toLowerCase();
  const put = await api("/trans/request?generatePutLink", {
    action: "generatePutLink", version: "1.0", taskId: "callrec-" + Date.now(), useSts: 1,
    fileSize: st.size, dirId, fileContentType: "audio/x-m4a",
    tag: {
      showName: JOB.showName, fileFormat: ext, fileType: "local", lang: "cn",
      roleSplitNum: JOB.roleSplitNum, translateSwitch: 0, transTargetValue: 0,
      originalTag: JSON.stringify({ isVideo: 0 }), client: "web",
    },
  }, 1);
  if (!put?.transId || !put?.sts) throw new EngineError("failed", "generatePutLink 没返回 transId/sts");
  // 先落盘 transId，再上传：之后任何一步失败都按 transId 续，不再重复上传。
  await fs.writeFile(JOB.progressPath, JSON.stringify({ transId: put.transId, stage: "uploading" }));
  await ossPut(put.sts, JOB.audio, st.size);
  await api("/trans/request?syncPutLink", { action: "syncPutLink", version: "1.0", fileLink: put.getLink, fileSize: st.size, transId: put.transId });
  await fs.writeFile(JOB.progressPath, JSON.stringify({ transId: put.transId, stage: "submitted" }));
  return put.transId;
}

// 状态：0=完成；1/2/3/4/11=排队、转写中或上传中；其它当失败。
// 2 且带 statusMsg（如 DefaultError）是服务端转写失败：不会自己恢复，重新上传同一个文件就能成功（2026-12-18 实测）。
const isFailed = (t) => t.status === 2 && !!t.statusMsg;
async function waitDone(transId, deadline) {
  let last = null;
  while (Date.now() < deadline) {
    const arr = await api("/trans/request?getTransStatus", { action: "getTransStatus", version: "1.0", userId: "", transIds: [transId], preview: 0 });
    last = arr?.[0];
    if (!last) throw new EngineError("failed", "阿里通义听悟里找不到记录 " + transId + "（可能被删）");
    if (last.status === 0) return last;
    if (isFailed(last) || ![1, 2, 3, 4, 11].includes(last.status)) {
      // 记成 failed：下次重试先移走这条失败记录，再重新上传
      await fs.writeFile(JOB.progressPath, JSON.stringify({ transId, stage: "failed" }));
      throw new EngineError("failed", "阿里通义听悟转写失败 status=" + last.status + " " + (last.statusMsg || ""));
    }
    await sleep(Math.min(30000, Math.max(5000, (last.duration || 60) * 20)));
  }
  throw new EngineError("timeout", "等转写超时，最后状态 status=" + last?.status + " progress=" + last?.progress);
}

// 摘要、要点在转写完成后才生成。status 0=完成，3=不生成（如内容太短），其它=生成中。
// 只等逐字稿文件里要用的卡片；「议程」章节卡片在短录音上可能一直不出，不等它（有议程摘要兜底）。
const NEEDED = ["fullSummary", "agendaSummary", "roleSummary", "keyWordsExtractor", "infoExtractor", "actionExtractor"];
async function fetchLab(transId, deadline) {
  let lab = null;
  for (;;) {
    lab = await api("/lab/getAllLabInfo", { action: "getAllLabInfo", content: ["labInfo", "labSummaryInfo"], transId });
    const cards = Object.values(lab?.labCardsMap || {}).flat();
    const pending = cards.filter((c) => NEEDED.includes(c.key) && ![0, 3].includes(c.status));
    if (pending.length === 0 || Date.now() > deadline) return { lab, pending: pending.map((c) => c.key) };
    await sleep(10000);
  }
}

async function transcribe() {
  await checkLogin();
  const dirId = await ensureFolder(JOB.folderName);
  let transId = JOB.transId;
  if (transId && JOB.stage !== "submitted") {
    // 上次没传完（uploading）或服务端转写失败（failed）：把这条我们自己建的记录移进回收站，再重新上传。
    await api("/trans/request?delTrans", { action: "delTrans", version: "1.0", userId: "", transIds: [transId], deletePermanently: false }).catch(() => {});
    transId = null;
  }
  transId = transId || (await findExisting(dirId, JOB.showName));
  let uploaded = false;
  if (!transId) { transId = await upload(dirId); uploaded = true; }
  else await fs.writeFile(JOB.progressPath, JSON.stringify({ transId, stage: "submitted" }));
  const deadline = Date.now() + JOB.waitSeconds * 1000;
  const status = await waitDone(transId, deadline);
  const res = await api("/trans/getTransResult", { action: "getTransResult", version: "1.0", transId });
  const { lab, pending } = await fetchLab(transId, Math.min(deadline, Date.now() + 180000));
  const out = {
    engine: "tingwu-web", transId, uploaded, dirId,
    url: ORIGIN + "/doc/transcripts/" + transId,
    duration: status.duration, wordCount: status.wordCount,
    result: res?.result ? JSON.parse(res.result) : { pg: [] },
    lab: lab?.labCardsMap || {}, labPending: pending,
  };
  await fs.writeFile(JOB.outPath, JSON.stringify(out));
  return { transId, uploaded, labPending: pending };
}

let result;
try {
  await openPage();
  if (JOB.op === "check") {
    await checkLogin();
    result = { ok: true };
    // 签到失败不影响转写
    if (JOB.signIn) try { await signIn(); result.signedIn = true; } catch (e) { result.signInError = e.message; }
  } else {
    result = { ok: true, ...(await transcribe()) };
  }
} catch (e) {
  result = { ok: false, error: { kind: e.kind || "failed", message: String(e?.message || e) } };
} finally {
  if (task) { try { await task.finish({ keep: [] }); } catch {} }
}
console.log("RESULT " + JSON.stringify(result));
