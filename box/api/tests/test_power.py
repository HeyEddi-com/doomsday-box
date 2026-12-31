"""Box power / reboot API."""

from __future__ import annotations

from pathlib import Path

from starlette.testclient import TestClient

from tests.conftest import claim_pin


def _claim(client: TestClient, storage: Path) -> None:
    pin = claim_pin(storage)
    res = client.post(
        "/api/setup",
        json={
            "claim_code": pin,
            "admin_password": "test-password-99",
            "network_mode": "lan",
        },
    )
    assert res.status_code == 200


def test_power_requires_auth(box):
    client, storage, _host, _main = box
    _claim(client, storage)
    client.cookies.clear()
    assert client.get("/api/power").status_code == 401
    assert client.post("/api/power/reboot").status_code == 401


def test_power_reboot_writes_flag(box):
    client, storage, host_state, _main = box
    _claim(client, storage)

    status = client.get("/api/power")
    assert status.status_code == 200
    assert status.json()["reboot_pending"] is False

    reboot = client.post("/api/power/reboot")
    assert reboot.status_code == 200
    body = reboot.json()
    assert body["reboot_pending"] is True
    assert body["reboot_supported"] is True
    assert "reboot" in body["message"].lower()

    flag = host_state / "power" / "reboot-requested"
    assert flag.is_file()
    power = (storage / "compose" / "power.json").read_text(encoding="utf-8")
    assert "reboot_requested_at" in power
