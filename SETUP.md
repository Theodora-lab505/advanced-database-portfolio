# Setup and Run Guide

## 1. Install the tools (Windows)

| Tool | Where | Notes |
|---|---|---|
| Git for Windows | https://git-scm.com/download/win | Accept the defaults |
| PostgreSQL 16 | https://www.postgresql.org/download/windows/ (EDB installer) | Remember the `postgres` password. The installer includes **pgAdmin 4** and **psql**. |
| MongoDB 9 + mongosh + Database Tools | Needed from Portfolio 4 | `winget install MongoDB.Server MongoDB.Shell MongoDB.DatabaseTools`. The server installs as the Windows service `MongoDB` on `127.0.0.1:27017` |

After installing PostgreSQL, add its `bin` folder to PATH so `psql` works in any terminal
(PowerShell):

```powershell
[Environment]::SetEnvironmentVariable("Path", $env:Path + ";C:\Program Files\PostgreSQL\16\bin", "User")
```

Close and reopen the terminal, then check:

```powershell
git --version
psql --version
```

## 2. Create the private GitHub repository

1. On github.com, create a **private** repository named `advanced-database-portfolio`. Do not add a README; this repo already has one.
2. In this folder, run:

```powershell
git init
git config user.name  "Your Name"
git config user.email "your-github-email@example.com"
git add .
git commit -m "Portfolio setup: repository structure and case study statement"
git branch -M main
git remote add origin https://github.com/<your-username>/advanced-database-portfolio.git
git push -u origin main
```

3. In the repo, go to **Settings → Collaborators** and add your lecturer/assessor so they can see the private repo.

## 3. Commit progressively

The brief grades *progressive* commits. Commit each piece of work after you have run it and saved the
evidence, rather than everything at once. Suggested commits for Portfolio 1:

1. `P1: case study statement and ER diagram`
2. `P1: relational schema with keys and constraints`
3. `P1: reference and sample data`
4. `P1: constraint test evidence and normalisation write-up`

## 4. Run Portfolio 1

```powershell
cd portfolio-1-database-design
createdb -U postgres kobotrust
psql -U postgres -d kobotrust -f 01_schema.sql
psql -U postgres -d kobotrust -f 02_seed_reference.sql
psql -U postgres -d kobotrust -f 03_seed_sample.sql
```

Capture the test output as evidence. Use `cmd /c` so both results and NOTICE messages go into the file:

```powershell
cmd /c "psql -U postgres -d kobotrust -f 04_constraint_tests.sql > evidence\04_constraint_tests_output.txt 2>&1"
```

Then follow the screenshot checklist in `portfolio-1-database-design/README.md`.

To rebuild from scratch at any time, re-run `01_schema.sql`. It drops and recreates all tables.
