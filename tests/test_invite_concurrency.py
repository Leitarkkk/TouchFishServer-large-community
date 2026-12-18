import threading

import pytest

from community_harness import Harness

N = 20


@pytest.fixture
def h():
    harness = Harness({"registration_mode": "invite", "invite_fail_rate_limit": 0})
    yield harness
    harness.close()


def _run_concurrent(h, code, names):
    barrier = threading.Barrier(len(names))
    results = {}

    def worker(name):
        client = h.app.test_client()  # 每线程独立 client
        barrier.wait()
        r = client.post(
            "/auth/register",
            json={"username": name, "password": "Passw0rd!x", "invite_code": code, "detail_error": True},
            headers={"X-TF-Plaintext": "1"},
        )
        results[name] = r.data

    threads = [threading.Thread(target=worker, args=(n,)) for n in names]
    [t.start() for t in threads]
    [t.join() for t in threads]
    return results


def _mint(h, max_uses):
    root = h.make_user("root_user", stat="root")
    return h.post("/admin/invite_codes/create", {"uid": root[0], "password": root[1], "max_uses": max_uses})


@pytest.mark.parametrize("max_uses", [1, 5, N])
def test_same_code_20_concurrent_registrations_never_oversell(h, max_uses):
    made = _mint(h, max_uses)
    names = ["racer%02d" % i for i in range(N)]
    results = _run_concurrent(h, made["code"], names)
    ok = [n for n, data in results.items() if data.endswith(b"True")]
    created = [n for n in names if h.users.username_query(n)]
    assert len(ok) == min(max_uses, N)
    assert sorted(created) == sorted(ok)  # 失败者没有遗留账号
    row = h.invites.get(made["id"])
    assert row[7] == len(ok) <= row[6]
    for n, data in results.items():
        if n not in ok:
            assert b"INVALID_INVITE_CODE" in data


def test_failed_registrations_roll_back_and_slots_stay_usable(h):
    made = _mint(h, 3)
    h.make_user("dupe_user")
    # 10 个并发请求全部使用已存在的用户名：全部失败，核销必须全部回滚
    results = _run_concurrent(h, made["code"], ["dupe_user"] * 10)
    assert not any(d.endswith(b"True") for d in results.values())
    assert h.invites.get(made["id"])[7] == 0
    # 名额完好，之后仍可用满 3 次
    ok = [n for n, d in _run_concurrent(h, made["code"], ["after%d" % i for i in range(6)]).items() if d.endswith(b"True")]
    assert len(ok) == 3 and h.invites.get(made["id"])[7] == 3


def test_mixed_duplicate_and_valid_registrations_do_not_starve_single_use_code(h):
    made = _mint(h, 1)
    h.make_user("existing_user")
    names = ["existing_user"] * 10 + ["legit_winner"]
    barrier = threading.Barrier(len(names))
    outcomes = [None] * len(names)

    def worker(idx, uname):
        client = h.app.test_client()
        barrier.wait()
        r = client.post(
            "/auth/register",
            json={"username": uname, "password": "Passw0rd!x", "invite_code": made["code"], "detail_error": True},
            headers={"X-TF-Plaintext": "1"},
        )
        outcomes[idx] = r.data

    threads = [threading.Thread(target=worker, args=(i, n)) for i, n in enumerate(names)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert outcomes[-1].endswith(b"True")
    assert h.users.username_query("legit_winner")
    assert h.invites.get(made["id"])[7] == 1


def test_concurrent_same_new_username_race_consumes_only_one_slot(h):
    made = _mint(h, 3)
    barrier = threading.Barrier(10)
    outcomes = [None] * 10

    def worker(idx):
        client = h.app.test_client()
        barrier.wait()
        r = client.post(
            "/auth/register",
            json={"username": "brand_new_race", "password": "Passw0rd!x", "invite_code": made["code"], "detail_error": True},
            headers={"X-TF-Plaintext": "1"},
        )
        outcomes[idx] = r.data

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(10)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert sum(1 for d in outcomes if d.endswith(b"True")) == 1
    assert h.invites.get(made["id"])[7] == 1


def test_concurrent_burst_from_single_ip_respects_fail_rate_limit():
    harness = Harness({"registration_mode": "invite", "invite_fail_rate_limit": 3})
    try:
        barrier = threading.Barrier(N)
        statuses = [None] * N

        def worker(idx):
            client = harness.app.test_client()
            barrier.wait()
            r = client.post(
                "/auth/register",
                json={"username": "burst%02d" % idx, "password": "Passw0rd!x", "invite_code": "BADCODE%03d" % idx, "detail_error": True},
                headers={"X-TF-Plaintext": "1"},
            )
            statuses[idx] = r.status_code

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(N)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        assert statuses.count(400) == 3
        assert statuses.count(429) == N - 3
    finally:
        harness.close()
