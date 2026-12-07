"""Copies GitHub's security alerts for the owner's app repos into a PRIVATE repo.
Never prints alert details or secret values: this job's log is public."""
import json, os, urllib.request, urllib.error, datetime

OWNER = "its2107org"
REPOS = ["Lumen", "Nudge", "Shelf", "Murmur", "Lamplight", "soundstage", "decant",
         "Agenda", "curfew", "Hex", "Stroll", "Trio"]
TOKEN = os.environ["GH_PAT"]

def get(path):
    items, page = [], 1
    while True:
        sep = "&" if "?" in path else "?"
        # Dependabot alerts reject the "page" parameter (they use cursors), so only ask for page 1 there.
        paging = f"per_page=100" if "dependabot" in path else f"per_page=100&page={page}"
        req = urllib.request.Request(f"https://api.github.com/repos/{OWNER}/{path}{sep}{paging}",
                                     headers={"Authorization": f"Bearer {TOKEN}", "Accept": "application/vnd.github+json",
                                              "X-GitHub-Api-Version": "2022-11-28"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                batch = json.load(r)
        except urllib.error.HTTPError as e:
            # 404 on code scanning just means no scan has finished yet.
            return {"error": e.code, "note": "no scan yet" if e.code == 404 else ""}
        items += batch
        if len(batch) < 100 or "dependabot" in path:
            return items
        page += 1

def keep(alert, kind):
    if kind == "secret":
        loc = alert.get("first_location_detected") or {}
        return {"number": alert.get("number"), "type": alert.get("secret_type_display_name") or alert.get("secret_type"),
                "path": loc.get("path"), "line": loc.get("start_line"), "commit": loc.get("commit_sha"),
                "validity": alert.get("validity"), "public_leak": alert.get("publicly_leaked"), "created": alert.get("created_at")}
    if kind == "code":
        inst = alert.get("most_recent_instance") or {}
        loc = inst.get("location") or {}
        rule = alert.get("rule") or {}
        return {"number": alert.get("number"), "rule": rule.get("id"), "severity": rule.get("security_severity_level") or rule.get("severity"),
                "description": rule.get("description"), "path": loc.get("path"), "line": loc.get("start_line"),
                "tool": (alert.get("tool") or {}).get("name"), "created": alert.get("created_at")}
    adv = alert.get("security_advisory") or {}
    dep = alert.get("dependency") or {}
    vuln = alert.get("security_vulnerability") or {}
    return {"number": alert.get("number"), "package": (dep.get("package") or {}).get("name"),
            "ecosystem": (dep.get("package") or {}).get("ecosystem"), "manifest": dep.get("manifest_path"),
            "scope": dep.get("scope"), "severity": adv.get("severity"), "summary": adv.get("summary"),
            "ghsa": adv.get("ghsa_id"), "fixed_in": (vuln.get("first_patched_version") or {}).get("identifier"),
            "created": alert.get("created_at")}

report = {"generated": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), "repos": {}}
for repo in REPOS:
    entry = {}
    for kind, path in (("secret", "secret-scanning/alerts?state=open"),
                       ("code", "code-scanning/alerts?state=open"),
                       ("dependabot", "dependabot/alerts?state=open")):
        got = get(f"{repo}/{path}")
        entry[kind] = got if isinstance(got, dict) else [keep(a, kind) for a in got]
    report["repos"][repo] = entry
    print(repo, {k: (len(v) if isinstance(v, list) else "n/a") for k, v in entry.items()})

os.makedirs("out", exist_ok=True)
with open("out/latest.json", "w") as f:
    json.dump(report, f, indent=1, sort_keys=True)
