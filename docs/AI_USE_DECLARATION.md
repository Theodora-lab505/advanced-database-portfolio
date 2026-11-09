# AI Use Declaration

> DRAFT: review this, edit it into your own words, and complete section 3 before you submit.

## 1. AI tool used

Claude (Anthropic), used through the Claude Code extension in VS Code.

## 2. What the AI tool was used for

- Scaffolding the repository structure and README templates
- Drafting SQL DDL, seed data and constraint-test scripts for the KoboTrust Digital case study
- Drafting the explanations of keys, constraints and normalisation, which I then reviewed and rewrote

The choice of case study, running the scripts, capturing evidence, interpreting results and the
technical reflection are my own work.

## 3. How the output was reviewed, corrected, tested and verified

*(Fill this in honestly as you go. For example:)*

- I ran every script on my local PostgreSQL 16 install and checked the output (see `evidence/` folders).
- I checked that the constraint tests reject invalid data for the stated reason.
- I changed ... because ...
- I confirmed the trial balance query returns zero and the balance audit shows no differences.
