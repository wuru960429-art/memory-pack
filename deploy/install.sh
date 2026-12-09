#!/bin/bash
# 值班机一键安装（在阿里云网页终端里跑，Ubuntu/Debian）
# 用法：curl -fsSL https://wuru960429-art.github.io/memory-pack/deploy/install.sh | bash
set -e
BASE=https://wuru960429-art.github.io/memory-pack/deploy
TEAM=/opt/team

echo "[1/5] 装基础工具"
apt-get update -qq >/dev/null 2>&1 || true
apt-get install -y -qq curl ca-certificates cron >/dev/null 2>&1 || true

echo "[2/5] 装 Node 20"
if ! command -v node >/dev/null 2>&1 || [ "$(node -v 2>/dev/null | cut -c2-3)" -lt 18 ] 2>/dev/null; then
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null 2>&1
  apt-get install -y -qq nodejs >/dev/null 2>&1
fi
node -v

echo "[3/5] 放文件到 $TEAM"
mkdir -p "$TEAM/tools/watchdog" "$TEAM/records"
curl -fsSL "$BASE/watch.sh"   -o "$TEAM/tools/watchdog/watch.sh"
curl -fsSL "$BASE/config.env" -o "$TEAM/tools/watchdog/config.env"
curl -fsSL "$BASE/tasks.json" -o "$TEAM/tools/watchdog/tasks.json"
curl -fsSL "$BASE/tg.mjs"     -o "$TEAM/tools/tg.mjs"
chmod +x "$TEAM/tools/watchdog/watch.sh"
# watch.sh 自己按脚本位置定位团队根目录（tools/watchdog/watch.sh 往上两级），
# 所以不再需要按本机路径做 sed 替换。装在非标准位置就运行时给 TEAM_ROOT=<路径>。
# 余额查询脚本默认留空（脚本会当读不到、报 WARN），有就 export BAL_CHK=<你的脚本>

echo "[4/5] 每小时跑一次"
( crontab -l 2>/dev/null | grep -v watchdog || true; \
  echo "5 * * * * cd $TEAM && bash tools/watchdog/watch.sh >> $TEAM/records/cron.log 2>&1" ) | crontab -
crontab -l

echo "[5/5] 首跑（没有密钥就会报 WARN，属正常）"
cd "$TEAM" && bash tools/watchdog/watch.sh || true

echo
echo "装完了。机器上现在有：$TEAM/tools/watchdog/watch.sh，每小时第 5 分钟跑一次。"
echo "下一步要给它两个密钥（DeepSeek / Telegram），还有 chat id，密钥到位后才会有告警。"
