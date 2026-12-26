"""Verify or publish an immutable arm64 engine asset in GeekerwanLab/GLaDiOS releases."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
from typing import Optional

REPO = "GeekerwanLab/GLaDiOS"
TAG_PREFIX = "build-deps-1023-arm64-"
NOTES = "GLaDiOS 1023 预编译引擎依赖，供协作开发时链接 iOS arm64 主程序。"


def _require(ok, message):
    if not ok:
        raise ValueError(message)


def _gh(*args, body=None):
    env = dict(os.environ, GH_HOST="github.com", GH_PROMPT_DISABLED="1",
               GH_NO_UPDATE_NOTIFIER="1", GH_DEBUG="")
    data = b"" if body is None else json.dumps(body).encode()
    try:
        result = subprocess.run(["gh", *args], env=env, input=data, capture_output=True, timeout=1200)
    except (OSError, subprocess.TimeoutExpired):
        raise ValueError("无法运行 gh 或请求超时，请检查 GitHub CLI 和网络连接。") from None
    _require(result.returncode == 0, "GitHub 请求失败。请核对仓库权限和发布状态后重试。")
    return result.stdout


def _api(path="", method="GET", **body):
    result = _gh("api", "--hostname", "github.com", "-X", method, "repos/" + REPO + path,
                 *(("--input", "-") if body else ()), body=body or None)
    data = json.loads(result)
    _require(isinstance(data, dict), "GitHub 响应格式异常。")
    return data


def _check_repo():
    repo = _api()
    _require(repo.get("full_name") == REPO, "目标仓库必须为 " + REPO)


def _remote(tag, filename, size, digest, upload):
    _check_repo()
    # The release-by-tag endpoint can miss unpublished drafts after an interrupted upload.
    ids = _gh("api", "--hostname", "github.com", f"repos/{REPO}/releases?per_page=100",
              "--paginate", "--jq", f'.[] | select(.tag_name == "{tag}") | .id').split()
    _require(len(ids) <= 1, "同一构建依赖标签存在多个发布或草稿。")
    if ids:
        rid = int(ids[0])
        release = _api(f"/releases/{rid}")
    else:
        _require(upload is not None, "仓库缺少已发布的构建依赖 " + tag)
        _check_repo()
        release = _api("/releases", "POST", tag_name=tag, target_commitish="main", name=tag,
                       draft=True, prerelease=True, body=NOTES)
        rid = release.get("id")
        _require(release.get("draft") is True, "未能创建构建依赖草稿。")
    _require(type(rid) is int and rid > 0, "构建发布 ID 无效。")
    path = f"/releases/{rid}"

    def verify(item, draft):
        _require(item.get("id") == rid and item.get("tag_name") == tag
                 and item.get("draft") is draft and item.get("prerelease") is True
                 and "body" in item and not any(marker in str(item["body"]).lower() for marker in ("[publish-gladios]", "[publish-ideck]")),
                 "构建依赖发布状态、标签或可见性冲突。")
        assets = item.get("assets")
        if draft:
            _require(item.get("target_commitish") == "main" and item["body"] == NOTES
                     and item.get("name") == tag, "检测到其他草稿，已停止发布。")
            if assets == []:
                return False
        _require(isinstance(assets, list), "构建依赖附件列表异常。")
        matches = [a for a in assets if isinstance(a, dict) and a.get("name") == filename]
        _require(len(matches) == 1, "构建依赖附件缺失或重复。")
        a = matches[0]
        _require(a.get("state") == "uploaded" and a.get("name") == filename
                 and a.get("size") == size and a.get("digest") == "sha256:" + digest,
                 "附件不完整或与锁定的版本冲突，未覆盖已有文件。")
        return True

    if upload is not None and release.get("draft") is True:
        if not verify(release, True):
            _check_repo()
            _gh("release", "upload", tag, str(upload), "--repo", "github.com/" + REPO)
        _require(verify(_api(path), True), "未找到已上传的构建依赖附件。")
        _check_repo()
        release = _api(path, "PATCH", draft=False, prerelease=True, make_latest="false", body=NOTES)
    verify(release, False)


def ensure(tag: str, filename: str, size: int, sha256: str, local: Optional[Path] = None) -> None:
    """Verify a release, allowing creation only for a verified, digest-named new input."""
    _require(type(size) is int and 0 < size < 2**31 and isinstance(sha256, str)
             and re.fullmatch("[0-9a-f]{64}", sha256), "无效的构建附件大小或摘要。")
    suffix = "v1" if tag == TAG_PREFIX + "v1" else sha256
    _require(tag == TAG_PREFIX + suffix and filename == f"iDeck-engine-1023-arm64-{suffix}.zip",
             "构建依赖的标签、文件名与摘要不匹配。")
    if local is None:
        return _remote(tag, filename, size, sha256, None)
    _require(not local.is_symlink() and local.is_file() and local.stat().st_size == size,
             "无效的本地引擎包。")
    # Upload the exact bytes hashed here even if a parallel build later updates local.
    with tempfile.TemporaryDirectory() as folder:
        snapshot = Path(folder) / filename
        h = hashlib.sha256()
        with local.open("rb") as src, snapshot.open("xb") as dst:
            for block in iter(lambda: src.read(1024 * 1024), b""):
                h.update(block)
                dst.write(block)
        _require(snapshot.stat().st_size == size and h.hexdigest() == sha256, "本地引擎包 SHA-256 不符。")
        _remote(tag, filename, size, sha256, snapshot if suffix != "v1" else None)
