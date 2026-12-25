#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "用法：$0 <html-file> [worker-name]" >&2
  exit 1
fi

HTML_FILE="$1"
DEFAULT_WORKER_NAME="$(basename "$HTML_FILE" .html | tr '[:upper:]_' '[:lower:]-' | sed -E 's/[^a-z0-9-]+/-/g; s/^-+//; s/-+$//' | cut -c1-63)"
DEFAULT_WORKER_NAME="${DEFAULT_WORKER_NAME:-html-report}"
DEFAULT_WORKER_NAME="${DEFAULT_WORKER_NAME%-}"
CLI_WORKER_NAME="${2:-}"

if [[ ! -f "$HTML_FILE" ]]; then
  echo "错误：找不到 HTML 文件：$HTML_FILE" >&2
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "错误：未找到 python3，请先安装 Python 3。" >&2
  exit 1
fi

echo "=========================================="
echo "  Cloudflare Workers 交互式部署脚本"
echo "=========================================="
echo "待部署文件：$HTML_FILE"
echo "提示：凭据输入时不回显、不落盘、不会出现在进程参数中。"
echo
echo "支持两种方式："
echo "  - API Token（推荐）：邮箱直接回车留空"
echo "  - Global API Key：输入登录邮箱 + Global API Key（支持 37 位十六进制及新版格式）"
echo

read -r -p "请输入 Cloudflare 登录邮箱 (使用 API Token 请直接回车): " CF_EMAIL
CF_EMAIL="${CF_EMAIL#"${CF_EMAIL%%[![:space:]]*}"}"
CF_EMAIL="${CF_EMAIL%"${CF_EMAIL##*[![:space:]]}"}"

while true; do
  read -r -s -p "请输入 Global API Key 或 API Token (输入不回显): " CF_SECRET
  echo
  if [[ -n "$CF_SECRET" ]]; then
    break
  fi
  echo "凭据不能为空，请重新输入。"
done

if [[ -n "$CLI_WORKER_NAME" ]]; then
  WORKER_NAME="$CLI_WORKER_NAME"
else
  read -r -p "请输入 Worker 名称 [默认: ${DEFAULT_WORKER_NAME}]: " WORKER_NAME
  WORKER_NAME="${WORKER_NAME:-$DEFAULT_WORKER_NAME}"
fi

if [[ ! "$WORKER_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
  echo "错误：Worker 名称仅允许小写字母、数字和连字符，且不能以连字符开头或结尾。" >&2
  exit 1
fi

cleanup() {
  unset CF_SECRET CF_EMAIL
}
trap cleanup EXIT

export CF_EMAIL CF_SECRET HTML_FILE WORKER_NAME

read -r -d '' PY_CODE <<'PYEOF' || true
import json
import os
import re
import sys
import urllib.error
import urllib.request
import uuid

EMAIL = os.environ.get("CF_EMAIL", "").strip()
RAW_SECRET = os.environ.get("CF_SECRET", "")
HTML_FILE = os.environ["HTML_FILE"]
WORKER_NAME = os.environ["WORKER_NAME"]
API_BASE = "https://api.cloudflare.com/client/v4"


def clean_secret(value: str) -> str:
    value = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z~]", "", value)
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        value = value[1:-1].strip()
    return value


SECRET = clean_secret(RAW_SECRET)
if not SECRET:
    print("错误：清洗空白/转义字符后凭据为空，请重新输入。", file=sys.stderr)
    sys.exit(1)

bad_chars = [ch for ch in SECRET if ord(ch) < 33 or ord(ch) > 126]
if bad_chars:
    print(
        f"错误：凭据中包含 {len(bad_chars)} 个非法字符（空格、控制字符或非 ASCII 字符），请检查粘贴内容。",
        file=sys.stderr,
    )
    sys.exit(1)

IS_GLOBAL_HEX = bool(re.fullmatch(r"[0-9a-fA-F]{37}", SECRET))
IS_PREFIXED_TOKEN = SECRET.startswith(("cfut_", "cfat_"))
FALLBACK_AUTH_MODE: str | None = None
if not EMAIL:
    AUTH_MODE = "token"
    print(f"已读取凭据：长度 {len(SECRET)} 字符，未填邮箱，使用 API Token（Authorization: Bearer）。")
elif IS_GLOBAL_HEX:
    AUTH_MODE = "global"
    print(f"已读取凭据：长度 {len(SECRET)} 字符，识别为 Global API Key（使用 X-Auth-Email + X-Auth-Key）。")
elif IS_PREFIXED_TOKEN:
    AUTH_MODE = "token"
    print(f"已读取凭据：长度 {len(SECRET)} 字符，检测到 API Token 前缀，使用 API Token（Authorization: Bearer）。")
else:
    AUTH_MODE = "global"
    FALLBACK_AUTH_MODE = "token"
    print(
        f"已读取凭据：长度 {len(SECRET)} 字符，已填邮箱，先按 Global API Key（X-Auth-Email + X-Auth-Key）验证，"
        "若失败将自动回退尝试 API Token（Authorization: Bearer）。"
    )


def build_auth_headers(mode: str) -> dict[str, str]:
    if mode == "global":
        return {"X-Auth-Email": EMAIL, "X-Auth-Key": SECRET}
    return {"Authorization": f"Bearer {SECRET}"}


def format_cf_errors(raw: str) -> str:
    try:
        err_json = json.loads(raw)
        parts = []
        for item in err_json.get("errors", []):
            msg = f"{item.get('code')}: {item.get('message')}"
            chain = item.get("error_chain") or []
            if chain:
                chain_msg = " -> ".join(f"{c.get('code')}: {c.get('message')}" for c in chain)
                msg = f"{msg} [{chain_msg}]"
            parts.append(msg)
        return "; ".join(parts) if parts else raw
    except Exception:
        return raw


def cf_request(
    method: str,
    path: str,
    data: bytes | None = None,
    content_type: str | None = None,
    auth_mode: str | None = None,
) -> dict:
    headers = {
        **build_auth_headers(auth_mode or AUTH_MODE),
        "Accept": "application/json",
        "User-Agent": "omp-cf-deploy/1.0",
    }
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(f"{API_BASE}{path}", data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            return json.loads(body)
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        detail = format_cf_errors(raw)
        raise RuntimeError(f"HTTP {e.code} 请求 {path} 失败：{detail}") from None
    except urllib.error.URLError as e:
        raise RuntimeError(f"网络请求 {path} 失败：{e.reason}") from None


def main() -> int:
    global AUTH_MODE
    print("\n[1/4] 正在验证凭据并获取 Cloudflare 账号列表...")
    try:
        acc_resp = cf_request("GET", "/accounts?per_page=50")
    except RuntimeError as first_err:
        if FALLBACK_AUTH_MODE and any(code in str(first_err) for code in ("HTTP 400", "HTTP 401", "HTTP 403")):
            print(f"  -> {AUTH_MODE} 模式验证失败，正在自动回退尝试 {FALLBACK_AUTH_MODE} 模式...")
            try:
                acc_resp = cf_request("GET", "/accounts?per_page=50", auth_mode=FALLBACK_AUTH_MODE)
                AUTH_MODE = FALLBACK_AUTH_MODE
                print(f"  -> 已切换为 {AUTH_MODE} 模式并验证通过。")
            except RuntimeError as second_err:
                raise RuntimeError(
                    f"两种认证模式均验证失败：\n"
                    f"  - X-Auth-Email/X-Auth-Key：{first_err}\n"
                    f"  - Authorization: Bearer：{second_err}\n"
                    "提示：请确认凭据是未吊销的 Global API Key 或 API Token。"
                ) from None
        else:
            raise

    if not acc_resp.get("success"):
        raise RuntimeError(f"获取账号失败：{acc_resp.get('errors')}")
    accounts = acc_resp.get("result") or []
    if not accounts:
        raise RuntimeError("未找到可用的 Cloudflare 账号，请检查凭据是否具有 Account Settings: Read 权限。")

    if len(accounts) == 1:
        account = accounts[0]
        print(f"已自动选择账号：{account['name']} ({account['id']})")
    else:
        print("检测到多个账号：")
        for idx, acc in enumerate(accounts, start=1):
            print(f"  {idx}. {acc['name']} ({acc['id']})")
        while True:
            choice = input(f"请选择账号编号 [1-{len(accounts)}]: ").strip()
            if choice.isdigit() and 1 <= int(choice) <= len(accounts):
                account = accounts[int(choice) - 1]
                break
            print("输入无效，请重新输入。")

    account_id = account["id"]

    print("\n[2/4] 正在检查 workers.dev 子域...")
    subdomain = None
    try:
        sub_resp = cf_request("GET", f"/accounts/{account_id}/workers/subdomain")
        if sub_resp.get("success") and (sub_resp.get("result") or {}).get("subdomain"):
            subdomain = sub_resp["result"]["subdomain"]
            print(f"当前 workers.dev 子域：{subdomain}.workers.dev")
    except RuntimeError as e:
        print(f"尚未检测到 workers.dev 子域（{e}）")

    if not subdomain:
        while True:
            new_sub = input("请输入你想创建的 workers.dev 子域前缀（例如 myname）: ").strip().lower()
            if re.fullmatch(r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?", new_sub):
                break
            print("子域前缀仅允许小写字母、数字和连字符，且不能以连字符开头或结尾。")
        payload = json.dumps({"subdomain": new_sub}).encode("utf-8")
        sub_create = cf_request("PUT", f"/accounts/{account_id}/workers/subdomain", payload, "application/json")
        if not sub_create.get("success"):
            raise RuntimeError(f"创建子域失败：{sub_create.get('errors')}")
        subdomain = sub_create["result"]["subdomain"]
        print(f"已创建子域：{subdomain}.workers.dev")

    print(f"\n[3/4] 正在上传 Worker 脚本：{WORKER_NAME} ...")
    with open(HTML_FILE, "r", encoding="utf-8") as f:
        html_content = f.read()

    worker_js = (
        f"const HTML = {json.dumps(html_content, ensure_ascii=False)};\n"
        "export default {\n"
        "  async fetch() {\n"
        "    return new Response(HTML, {\n"
        "      headers: {\n"
        '        "content-type": "text/html; charset=utf-8",\n'
        '        "cache-control": "public, max-age=300",\n'
        "      },\n"
        "    });\n"
        "  },\n"
        "};\n"
    )

    metadata = json.dumps(
        {"main_module": "worker.js", "compatibility_date": "2025-01-01"},
        ensure_ascii=False,
    )
    boundary = f"----ompBoundary{uuid.uuid4().hex}"
    body_parts = [
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="metadata"\r\n'
        "Content-Type: application/json\r\n\r\n"
        f"{metadata}\r\n",
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="worker.js"; filename="worker.js"\r\n'
        "Content-Type: application/javascript+module\r\n\r\n"
        f"{worker_js}\r\n",
        f"--{boundary}--\r\n",
    ]
    body_bytes = "".join(body_parts).encode("utf-8")

    deploy_resp = cf_request(
        "PUT",
        f"/accounts/{account_id}/workers/scripts/{WORKER_NAME}",
        body_bytes,
        f"multipart/form-data; boundary={boundary}",
    )
    if not deploy_resp.get("success"):
        raise RuntimeError(f"部署 Worker 失败：{deploy_resp.get('errors')}")

    print("\n[4/4] 正在启用 workers.dev 访问地址...")
    route_resp = cf_request(
        "POST",
        f"/accounts/{account_id}/workers/scripts/{WORKER_NAME}/subdomain",
        json.dumps({"enabled": True}).encode("utf-8"),
        "application/json",
    )
    if not route_resp.get("success"):
        raise RuntimeError(f"启用 workers.dev 失败：{route_resp.get('errors')}")

    url = f"https://{WORKER_NAME}.{subdomain}.workers.dev"
    print("\n==========================================")
    print("  部署成功！")
    print(f"  访问地址：{url}")
    print("==========================================")

    try:
        probe = urllib.request.Request(url, method="GET", headers={"User-Agent": "omp-cf-deploy/1.0"})
        with urllib.request.urlopen(probe, timeout=15) as r:
            print(f"探活结果：HTTP {r.status} ({r.headers.get('Content-Type', '')})")
    except Exception as e:
        print(f"探活提示：{e}（新部署的 workers.dev 域名通常需几秒到一分钟生效，稍后刷新浏览器即可）")

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as err:
        print(f"\n错误：{err}", file=sys.stderr)
        sys.exit(1)
PYEOF

python3 -c "$PY_CODE"
