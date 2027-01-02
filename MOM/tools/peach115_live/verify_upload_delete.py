#!/usr/bin/env python3
"""非破坏性 115 上传/删除实测：只创建并清理本脚本拥有的临时对象。

用法：python3 verify_upload_delete.py CREDENTIAL_JSON OUTPUT_JSON
不会读取垃圾识别结果，也不会选择任何既有用户文件删除。
"""

from __future__ import annotations

import base64
import concurrent.futures
import datetime as dt
import json
import os
import secrets
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

WRITE_UA = "Mozilla/5.0 115Browser/36.0.1"
BROWSER_UA = "Mozilla/5.0 115Browser/27.0.5.7"
ACCEPT = "Application/json, text/plain, */*"


class ProbeFailure(RuntimeError):
    pass


class UploadHTTPFailure(ProbeFailure):
    def __init__(self, status: int):
        super().__init__(f"OSS 上传失败 HTTP {status}")
        self.status = status


class API:
    def __init__(self, cookie: str):
        self.cookie = cookie

    def request(self, url: str, *, method: str = "GET", body: bytes | None = None,
                content_type: str | None = None, write_ua: bool = True,
                include_cookie: bool = True, timeout: float = 30) -> tuple[int, bytes]:
        headers = {
            "User-Agent": WRITE_UA if write_ua else BROWSER_UA,
            "Accept": ACCEPT,
        }
        if include_cookie:
            headers["Cookie"] = self.cookie
        if urllib.parse.urlsplit(url).hostname or "":
            host = (urllib.parse.urlsplit(url).hostname or "").lower()
            if host.endswith("115.com"):
                headers["Referer"] = "https://115.com/"
                headers["X-Requested-With"] = "XMLHttpRequest"
        if content_type:
            headers["Content-Type"] = content_type
        request = urllib.request.Request(url, data=body, headers=headers, method=method)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            return error.code, error.read()

    def json_request(self, url: str, *, method: str = "GET", fields=None,
                     write_ua: bool = True) -> tuple[int, dict]:
        body = None
        content_type = None
        if fields is not None:
            body = urllib.parse.urlencode(fields).encode()
            content_type = "application/x-www-form-urlencoded; charset=utf-8"
        status, raw = self.request(
            url, method=method, body=body, content_type=content_type, write_ua=write_ua
        )
        try:
            payload = json.loads(raw)
        except Exception as error:
            raise ProbeFailure(f"JSON 解析失败 HTTP {status}") from error
        return status, payload

    def browse(self, cid: str, limit: int = 100) -> dict:
        query = urllib.parse.urlencode({
            "cid": cid, "offset": 0, "limit": limit,
            "order": "user_ptime", "asc": 0, "show_dir": 1, "cur": 1,
        })
        status, payload = self.json_request("https://webapi.115.com/files?" + query)
        if status != 200 or not payload.get("state"):
            raise ProbeFailure(f"目录读取失败 HTTP {status}")
        return payload

    def create_directory(self, parent: str, name: str) -> str:
        status, payload = self.json_request(
            "https://webapi.115.com/files/add", method="POST",
            fields=[("pid", parent), ("cname", name), ("filename", name)],
        )
        data = payload.get("data") if isinstance(payload.get("data"), dict) else {}
        for container in (payload, data):
            for key in ("cid", "category_id", "file_id", "fid", "id"):
                value = container.get(key)
                if value is not None and str(value):
                    return str(value)
        raise ProbeFailure(f"新建目录未返回 ID HTTP {status}")

    def prepare_upload(self, name: str, size: int, directory: str) -> dict:
        status, payload = self.json_request(
            "https://uplb.115.com/3.0/sampleinitupload.php", method="POST",
            fields=[("filename", name), ("filesize", str(size)),
                    ("target", "U_1_" + directory)], write_ua=False,
        )
        if status in (405, 429):
            raise ProbeFailure(f"上传初始化触发限流 HTTP {status}")
        data = payload.get("data") if isinstance(payload.get("data"), dict) else {}

        def value(*keys):
            for container in (payload, data):
                for key in keys:
                    found = container.get(key)
                    if found is not None and str(found):
                        return str(found)
            return ""

        ticket = {
            "host": value("host"), "object": value("object"),
            "callback": value("callback"), "accessid": value("accessid", "OSSAccessKeyId"),
            "policy": value("policy"), "signature": value("signature"),
        }
        host = urllib.parse.urlsplit(ticket["host"])
        trusted = host.scheme == "https" and any(
            (host.hostname or "").lower().endswith(suffix)
            for suffix in (".aliyuncs.com", ".aliyuncdn.com", ".115.com", ".115cdn.com")
        )
        if not trusted or not all(ticket[key] for key in ("object", "accessid", "policy", "signature")):
            raise ProbeFailure(f"上传初始化凭证不完整或主机不可信 HTTP {status}")
        ticket["prefix"] = reusable_prefix(ticket["policy"])
        ticket["reusable"] = bool(ticket["prefix"])
        return ticket

    def commit_upload(self, ticket: dict, content: bytes, name: str, reuse: bool) -> int:
        key = ticket["prefix"] + name if reuse and ticket["reusable"] else ticket["object"]
        boundary = "----MOMPeach" + secrets.token_hex(16)
        fields = [
            ("name", name), ("key", key), ("policy", ticket["policy"]),
            ("OSSAccessKeyId", ticket["accessid"]), ("success_action_status", "200"),
            ("callback", ticket["callback"]), ("signature", ticket["signature"]),
        ]
        body = bytearray()
        for field, value in fields:
            body.extend(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{field}\"\r\n\r\n{value}\r\n".encode())
        safe_name = name.replace('"', "_")
        body.extend(f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{safe_name}\"\r\nContent-Type: application/octet-stream\r\n\r\n".encode())
        body.extend(content)
        body.extend(f"\r\n--{boundary}--\r\n".encode())
        status, _ = self.request(
            ticket["host"], method="POST", body=bytes(body),
            content_type="multipart/form-data; boundary=" + boundary,
            include_cookie=False, timeout=45,
        )
        if not 200 <= status < 300:
            raise UploadHTTPFailure(status)
        return status

    def delete_ids(self, identifiers: list[str]) -> int:
        if not identifiers or any(not value.isdigit() or value == "0" for value in identifiers):
            raise ProbeFailure("删除 ID 未通过纯数字校验")
        body = "&".join([f"fid[{index}]={value}" for index, value in enumerate(identifiers)] + ["ignore_warn=1"]).encode()
        status, raw = self.request(
            "https://webapi.115.com/rb/delete", method="POST", body=body,
            content_type="application/x-www-form-urlencoded; charset=utf-8",
        )
        try:
            payload = json.loads(raw)
        except Exception as error:
            raise ProbeFailure(f"删除响应解析失败 HTTP {status}") from error
        explicit_success = payload.get("state") is True or payload.get("success") is True
        code = payload.get("errno", payload.get("errNo"))
        if status in (405, 429) or not (explicit_success or code in (0, "0")):
            raise ProbeFailure(f"删除失败 HTTP {status} code={code}")
        return status


def reusable_prefix(raw_policy: str) -> str:
    try:
        normalized = raw_policy.replace("-", "+").replace("_", "/")
        policy = json.loads(base64.b64decode(normalized + "===").decode())
        for condition in policy.get("conditions") or []:
            if isinstance(condition, list) and len(condition) >= 3:
                op, field, value = condition[:3]
                if field == "$key":
                    if str(op).lower() == "eq":
                        return ""
                    if str(op).lower() == "starts-with" and value:
                        return str(value)
    except Exception:
        return ""
    return ""


class InitPacer:
    def __init__(self):
        self.condition = threading.Condition()
        self.slots = [0.0, 0.0]

    def acquire(self):
        with self.condition:
            while True:
                now = time.monotonic()
                lane = min(range(2), key=lambda index: self.slots[index])
                available = self.slots[lane]
                if available <= now:
                    # 只有真正取得车道时才预留下一段，等待者不得把未来时隙无限往后推。
                    self.slots[lane] = now + 1.5
                    self.condition.notify_all()
                    return
                self.condition.wait(timeout=available - now)


def run() -> dict:
    credential_path, output_path = Path(sys.argv[1]), Path(sys.argv[2])
    account = json.loads(credential_path.read_text())["accounts"][0]
    api = API(account["cookie"])
    # 旧凭据中的挂载可能已迁移；接口验收只在根目录创建专用临时目录。
    parent = "0"
    run_name = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S") + "-" + secrets.token_hex(3)
    directory_name = "MOM-API-PROBE-" + run_name
    expected = {
        f"mom-api-probe-{run_name}-{task}-{item}.nfo":
        (f"<?xml version=\"1.0\"?><movie><title>MOM API PROBE {run_name} {task} {item}</title></movie>" ).encode()
        for task in range(2) for item in range(2)
    }
    result = {
        "timestamp": dt.datetime.now(dt.timezone.utc).isoformat(),
        "scope": "new temporary directory and its four new test files only",
        "task_lanes": 2, "file_channels": 4, "initialization_lanes": 2,
        "directory_created": False, "upload_success_count": 0,
        "upload_listed_count": 0, "delete_files_http": None,
        "delete_directory_http": None, "files_absent_after_delete": False,
        "directory_absent_after_delete": False, "cleanup_errors": [],
    }
    directory_id = ""
    pacer = InitPacer()
    ticket_lock = threading.Lock()
    shared_ticket = {}
    file_pool = concurrent.futures.ThreadPoolExecutor(max_workers=4)
    task_pool = concurrent.futures.ThreadPoolExecutor(max_workers=2)

    def upload_one(name: str):
        content = expected[name]
        with ticket_lock:
            ticket = shared_ticket.get("value")
            reuse = ticket is not None
        if ticket is None:
            pacer.acquire()
            ticket = api.prepare_upload(name, len(content), directory_id)
            if ticket["reusable"]:
                with ticket_lock:
                    shared_ticket.setdefault("value", ticket)
        try:
            status = api.commit_upload(ticket, content, name, reuse)
        except UploadHTTPFailure as failure:
            guard = 400 <= failure.status < 500 and failure.status not in (408, 429)
            if not guard:
                raise
            # 与 App 一致：OSS 明确返回可刷票的 4xx 后，重新取票再试一次。
            pacer.acquire()
            ticket = api.prepare_upload(name, len(content), directory_id)
            if ticket["reusable"]:
                with ticket_lock:
                    shared_ticket["value"] = ticket
            status = api.commit_upload(ticket, content, name, False)
        return name, status

    def upload_task(task: int):
        names = [name for name in expected if f"-{task}-" in name]
        futures = [file_pool.submit(upload_one, name) for name in names]
        return [future.result() for future in futures]

    def owned_file_ids() -> list[str]:
        if not directory_id:
            return []
        try:
            rows = api.browse(directory_id).get("data") or []
        except Exception as error:
            result["cleanup_errors"].append(type(error).__name__)
            return []
        identifiers = []
        for row in rows:
            if row.get("n") in expected:
                value = row.get("fid") or row.get("file_id")
                if value is not None and str(value).isdigit():
                    identifiers.append(str(value))
        return identifiers

    def cleanup():
        identifiers = owned_file_ids()
        if identifiers:
            try:
                api.delete_ids(identifiers)
            except Exception as error:
                result["cleanup_errors"].append("files:" + type(error).__name__)
        if directory_id:
            try:
                api.delete_ids([directory_id])
            except Exception as error:
                result["cleanup_errors"].append("directory:" + type(error).__name__)

    try:
        directory_id = api.create_directory(parent, directory_name)
        result["directory_created"] = True
        started = time.monotonic()
        task_futures = [task_pool.submit(upload_task, task) for task in range(2)]
        uploaded = [item for future in task_futures for item in future.result()]
        result["upload_success_count"] = len({name for name, _ in uploaded})
        result["upload_elapsed_seconds"] = round(time.monotonic() - started, 3)
        result["upload_http_statuses"] = sorted({status for _, status in uploaded})

        rows = api.browse(directory_id).get("data") or []
        owned_rows = [row for row in rows if row.get("n") in expected]
        result["upload_listed_count"] = len(owned_rows)
        identifiers = []
        for row in owned_rows:
            value = row.get("fid") or row.get("file_id")
            if value is None or not str(value).isdigit():
                raise ProbeFailure("上传回读条目缺少数字文件 ID")
            identifiers.append(str(value))
        if len(identifiers) != len(expected):
            raise ProbeFailure("上传回读数量不完整")
        result["delete_files_http"] = api.delete_ids(identifiers)

        remaining = owned_file_ids()
        result["files_absent_after_delete"] = not remaining
        if remaining:
            raise ProbeFailure("删除后仍能读取到本次测试文件")
        result["delete_directory_http"] = api.delete_ids([directory_id])
        parent_rows = api.browse(parent, limit=1000).get("data") or []
        # 115 对已不存在的目录也可能返回 state=true 的空页；父目录条目消失才是可靠回读证据。
        result["directory_absent_after_delete"] = all(row.get("n") != directory_name for row in parent_rows)
        if not result["directory_absent_after_delete"]:
            raise ProbeFailure("父目录回读仍包含本次临时目录")
        directory_id = ""
        result["success"] = True
    except Exception as error:
        result["success"] = False
        result["error_type"] = type(error).__name__
        result["error"] = str(error)[:240]
        cleanup()
    finally:
        task_pool.shutdown(wait=True)
        file_pool.shutdown(wait=True)

    result["cleanup_ok"] = not result["cleanup_errors"] and not directory_id
    output_path.write_text(json.dumps(result, ensure_ascii=False, indent=2))
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return result


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: verify_upload_delete.py CREDENTIAL_JSON OUTPUT_JSON")
    run()
