#!/bin/bash
# 预警守卫 watch.sh —— 余额 / 团队停摆 / 心跳断
# 设计原则：能提前量的指标才报警；同一告警 6 小时内只报一次，不刷屏。
# 阈值在 tools/watchdog/config.env，改阈值不用改脚本。
set -u

# 团队根目录：默认取本脚本往上两级（tools/watchdog/watch.sh -> 团队根），可用 TEAM_ROOT 覆盖
ROOT="${TEAM_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
W="$ROOT/tools/watchdog"
LOG="$ROOT/records/预警日志.md"
STATE="$W/state.env"
BAL_CHK="${BAL_CHK:-}"   # 余额查询脚本路径，本机没有就留空（脚本会当读不到报 WARN）

[ -f "$W/config.env" ] && . "$W/config.env"
BAL_WARN=${BAL_WARN:-20}
BAL_FREEZE=${BAL_FREEZE:-10}
TEAM_STALE_H=${TEAM_STALE_H:-24}
HB_STALE_H=${HB_STALE_H:-3}
REMIND_GAP=${REMIND_GAP:-21600}   # 6 小时

NOW=$(date +%s)
TS=$(date +%Y-%m-%dT%H:%M:%S%z)

# ---------- 1) 余额 ----------
BAL_LINE=$(printf '%s' "${DSH_SECRET_DEEPSEEK_API_KEY:-}" | node "$BAL_CHK" 2>/dev/null | grep '^### BALANCE=' | tail -1)
BAL_NUM=$(printf '%s' "$BAL_LINE" | sed -n 's/.*BALANCE=ok \([0-9][0-9.]*\).*/\1/p')
[ -z "$BAL_NUM" ] && BAL_NUM="-1"

# ---------- 2) 新鲜度（node 算毫秒差，bash 只拿数） ----------
AGE_JSON=$(WATCH_RECORDS="$ROOT/records" node -e '
const fs=require("fs"),p=require("path");
const R=process.env.WATCH_RECORDS;
let newest=0;
try{
  for(const f of fs.readdirSync(R)){
    const s=fs.statSync(p.join(R,f));
    if(s.isFile()&&s.mtimeMs>newest)newest=s.mtimeMs;
  }
}catch(e){}
const hb=p.join(R,"自驱动-回执.md");
let hbAge=-1;
try{hbAge=Date.now()-fs.statSync(hb).mtimeMs}catch(e){hbAge=-1}
const teamAge=newest?Date.now()-newest:-1;
console.log(JSON.stringify({teamH:teamAge<0?-1:+(teamAge/3600000).toFixed(1),hbH:hbAge<0?-1:+(hbAge/3600000).toFixed(1)}));
')
TEAM_H=$(printf '%s' "$AGE_JSON" | sed -n 's/.*"teamH":\([0-9.-]*\).*/\1/p')
HB_H=$(printf '%s' "$AGE_JSON" | sed -n 's/.*"hbH":\([0-9.-]*\).*/\1/p')

# ---------- 2.5) 逾期任务（tasks.json 里 deadline 已过且未完成） ----------
OVERDUE=$(WATCH_TASKS="$W/tasks.json" node -e '
const fs=require("fs");
const P=process.env.WATCH_TASKS;
let t=[];
try{t=JSON.parse(fs.readFileSync(P,"utf8"))}catch(e){}
const now=Date.now();
const od=t.filter(x=>x&&x.status!=="done"&&x.deadline&&Date.parse(x.deadline)<now);
console.log(JSON.stringify({n:od.length,names:od.map(x=>x.task).slice(0,3)}));
')
OD_N=$(printf '%s' "$OVERDUE" | sed -n 's/.*"n":\([0-9]*\).*/\1/p')
OD_N=${OD_N:-0}
OD_NAMES=$(printf '%s' "$OVERDUE" | sed -n 's/.*"names":\[\(.*\)\]}.*/\1/p' | tr ',' '；' | tr -d '"')

# ---------- 3) 判定（本机 sort 不支持 -g，数值比较用 awk） ----------
is_lt() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a<b)}'; }
is_gt() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a>b)}'; }

LEVEL=OK
REASON=""
if [ "$BAL_NUM" = "-1" ]; then
  LEVEL=WARN; REASON="余额读不到（密钥或网络问题）"
elif is_lt "$BAL_NUM" "$BAL_FREEZE"; then
  LEVEL=RED; REASON="余额 ${BAL_NUM} 低于冻结线 ${BAL_FREEZE}，停开新活"
elif is_lt "$BAL_NUM" "$BAL_WARN"; then
  LEVEL=WARN; REASON="余额 ${BAL_NUM} 低于预警线 ${BAL_WARN}"
fi
if [ "$TEAM_H" != "-1" ] && is_gt "$TEAM_H" "$TEAM_STALE_H"; then
  [ "$LEVEL" = "OK" ] && LEVEL=WARN
  REASON="${REASON:+$REASON；}团队 ${TEAM_H}h 没有新产出"
fi
if [ "$HB_H" != "-1" ] && is_gt "$HB_H" "$HB_STALE_H"; then
  [ "$LEVEL" = "OK" ] && LEVEL=WARN
  REASON="${REASON:+$REASON；}心跳 ${HB_H}h 未更新"
fi
if [ "${GAP_ALERT:-0}" -eq 1 ]; then
  [ "$LEVEL" = "OK" ] && LEVEL=WARN
  REASON="${REASON:+$REASON；}断线 ${GAP_MIN} 分钟（上次运行距今）"
fi
if [ "${OD_N:-0}" -gt 0 ]; then
  [ "$LEVEL" = "OK" ] && LEVEL=WARN
  REASON="${REASON:+$REASON；}${OD_N} 件任务逾期（${OD_NAMES}）"
fi

# ---------- 3.5) 断线自检：上次跑到这次隔了多久 ----------
GAP_MIN=0
[ -f "$STATE" ] && . "$STATE"
if [ -n "${LAST_RUN:-}" ]; then
  GAP_MIN=$(( (NOW - LAST_RUN) / 60 ))
fi
# 正常间隔 60 分钟；超过 100 分钟即认为中间被系统挂起过
if [ "$GAP_MIN" -gt 100 ]; then
  GAP_ALERT=1
else
  GAP_ALERT=0
fi

# ---------- 4) 去重 ----------
SIG="${LEVEL}|${REASON}"
LAST_SIG=""; LAST_SENT=0
[ -f "$STATE" ] && . "$STATE"
NEED_SEND=0
if [ "$LEVEL" != "OK" ]; then
  if [ "$SIG" != "${LAST_SIG:-}" ]; then NEED_SEND=1
  elif [ $((NOW - ${LAST_SENT:-0})) -ge "$REMIND_GAP" ]; then NEED_SEND=1
  fi
fi

# ---------- 5) 日志 ----------
[ -f "$LOG" ] || printf '# 预警日志（watch.sh 自动追加）\n\n时刻 | 余额 | 团队产出距今 | 心跳距今 | 结论 | 处理\n---|---|---|---|---|---\n' > "$LOG"
printf '%s | %s | %sh | %sh | 逾期%s | %s%s | %s\n' "$TS" "$BAL_NUM" "$TEAM_H" "$HB_H" "$OD_N" "$LEVEL" "${REASON:+（$REASON）}" "$([ "$NEED_SEND" = "1" ] && echo 已通知 || echo 未通知)" >> "$LOG" 

# ---------- 6) 通知 ----------
if [ "$NEED_SEND" = "1" ] && [ -n "${DSH_SECRET_TELEGRAM_BOT_TOKEN:-}" ]; then
  MSG="[预警 $LEVEL] $REASON
余额 $BAL_NUM｜团队产出 ${TEAM_H}h 前｜心跳 ${HB_H}h 前
时刻 $TS
处置：$([ "$LEVEL" = "RED" ] && echo '冻结新活，只做核对与收尾' || echo '降速，先做不用花钱的整理')"
  printf '%s' "$DSH_SECRET_TELEGRAM_BOT_TOKEN" | node "$ROOT/tools/tg.mjs" send "$MSG" >/dev/null 2>&1 && LAST_SENT=$NOW
fi
# ---------- 7) 流量（GitHub traffic，失败不影响值守） ----------
DSH_SECRET_GITHUB_PAT_PUBLISH="${DSH_SECRET_GITHUB_PAT_PUBLISH:-}" node "$ROOT/tools/watchdog/traffic.mjs" >/dev/null 2>&1 || true

printf 'LAST_SIG=%q\nLAST_SENT=%s\nLAST_RUN=%s\n' "$SIG" "$LAST_SENT" "$NOW" > "$STATE"

echo "$TS $LEVEL 余额=$BAL_NUM 团队=${TEAM_H}h 心跳=${HB_H}h 逾期=${OD_N:-0} 间隔=${GAP_MIN}分 ${REASON:+($REASON)} $([ "$NEED_SEND" = "1" ] && echo 已通知 || echo 未通知)"
