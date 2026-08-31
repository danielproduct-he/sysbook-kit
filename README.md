# Sysbook Kit

**A library of reusable, versioned system procedures and fixes.**  
Provides copy-pasteable, testable runbooks for recurring technical problems across multiple domains (Homebrew, Docker, Git, networking, etc.).

---

## Repo Structure

```

sysbook-kit/
├── README.md
├── procedures/              # all procedure files go here
│   ├── homebrew--multi-user-access--v1.0.md
│   ├── network--block-hostname--v1.0.md
│   └── ...                  # add more procedures here
├── scripts/                 # runnable utilities referenced by procedures
│   └── blockhost.sh
├── skills/                  # agent-oriented runbooks (SKILL.md per folder)
└── templates/               # optional: skeleton templates for new procedures

```

- **procedures/** — contains all procedure Markdown files using the naming pattern:  
```

<category>--<short-description>--v<major>.<minor>.md

```
- **scripts/** — self-contained shell utilities that a procedure installs or invokes (e.g. `blockhost.sh`).
- **templates/** — optional folder for boilerplate procedure files with YAML front-matter.

---

## File Naming Conventions

- **Category** — high-level domain (homebrew, docker, git, network…).  
- **Short Description** — concise problem/fix summary, lowercase, dash-separated.  
- **Version** — semantic versioning (v1.0, v1.1…).

**Example:**  
```

homebrew--multi-user-access--v1.0.md
git--stash-unstaged-changes--v1.0.md
docker--cgroup-permissions--v1.0.md

```

---

## Adding a New Procedure

1. Copy a template from `templates/` or create a new `.md` file.  
2. Follow the naming pattern.  
3. Include sections:  
   - Description  
   - Prerequisites  
   - Variables (if applicable)  
   - Procedure Steps  
   - Verification  
   - Notes / Best Practices  
4. Commit to the `procedures/` folder.

---

## Searching & Automation

- Even with a flat `procedures/` folder, you can search by category or keyword:  
```bash
grep -iR "multi-user-access" procedures/
```

* Optional: future tooling can parse YAML front-matter for automated usage or integration with agents.

---

## Best Practices

* Keep procedures **short, reproducible, and testable**.
* Avoid including sensitive credentials in files.
* Use versioning for updates to track changes.
* Treat this repo as a **living library**: add, update, and refine procedures over time.

---

## License

MIT License © Your Name