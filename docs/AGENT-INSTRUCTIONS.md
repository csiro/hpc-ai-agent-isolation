# Installing HPC Agent Instructions

The suite includes complementary instruction files for AI agents:

- `AGENTS-hpc-general.md` — portable defaults for responsible use of shared HPC systems.
- `AGENTS-hpc-csiro.md` — CSIRO-specific cluster, scheduler, storage, and support guidance.
  At another HPC site, replace this with an equivalent site-specific file.
- `AGENTS-hpc-isolation.md` — additional rules that apply while using this isolation suite.
- `AGENTS-claude-science.md` — general Claude Science instructions covering
  SDK operations, artifacts, execution environments, and HPC integration.
- `AGENTS-hpc-sensitive-information.md` — optional overlay with detailed guidance
  on restricted, regulated, and sensitive information.

These files are installed under `PREFIX/namespace-isolation-suite/AGENTS-instructions/`. The installer
deliberately does **not** copy them into arbitrary projects or modify a project's
existing `AGENTS.md`, `CLAUDE.md`, or other agent configuration. Project ownership
and agent-discovery mechanisms vary, and silently changing project instructions
would be unsafe.

`AGENTS-hpc-general.md` and the bundled site overlay `AGENTS-hpc-csiro.md` are
**provided as baselines. They are not official and might not be comprehensive**. Review and
adapt them for the current site and project, and give precedence to current
organisation, administrator, security, and project-owner instructions. The isolation
suite should be used only when the agent has appropriate HPC-use guidance in effect.

Do not assume that an agent automatically discovers files merely because their names
begin with `AGENTS-`. Arrange for the project's normal agent instruction mechanism to
load them explicitly.

## Optional Sensitive-Information Overlay

When appropriate for the site or project, include
`AGENTS-hpc-sensitive-information.md` alongside the general, site, and isolation
instructions. It is bundled with the suite but is not part of the default set
shown below. Copy it to the same instruction location and explicitly add it to
the project's include/read list; for Claude Science, include its guidance in
the project's custom instructions. The general file retains its basic access
and authorisation rules regardless of whether this overlay is selected.

## Mode 2: Agent Runs on the HPC System

In Mode 2 the user normally starts the isolated agent from the top-level project
directory. A simple setup is to copy the relevant instruction files into that directory:

```bash
cp PREFIX/namespace-isolation-suite/AGENTS-instructions/AGENTS-hpc-general.md PROJECT/
cp PREFIX/namespace-isolation-suite/AGENTS-instructions/AGENTS-hpc-csiro.md PROJECT/
cp PREFIX/namespace-isolation-suite/AGENTS-instructions/AGENTS-hpc-isolation.md PROJECT/
```

Then add a short instruction to the project's normal `AGENTS.md`, `CLAUDE.md`, or other
supported project-instruction file telling the agent to read and follow those three
files. For example:

```text
Before doing HPC work, read and follow:
- ./AGENTS-hpc-general.md
- ./AGENTS-hpc-csiro.md
- ./AGENTS-hpc-isolation.md
```

Use the agent's native include/import syntax instead when that is supported and preferred.
The important point is that the files are referenced explicitly; discovery of the
additional filenames is not assumed.

For a non-CSIRO installation, copy the general and isolation files plus the appropriate
site-specific replacement for `AGENTS-hpc-csiro.md`.

## Mode 1: Agent Runs on the User's Computer

Mode 1 has two project locations that must not be conflated:

1. the **local project/workspace** on the computer where the agent runs; and
2. the **remote project directory** on the HPC filesystem reached through the scoped SSH
   connection.

Unless the particular agent explicitly documents otherwise, assume that its normal
`AGENTS.md`/project-instruction discovery applies to the **local** project only. A copy of
an instruction file in the remote HPC project is not, by itself, evidence that the local
agent has read it.

For the portable setup, place copies of the relevant `AGENTS-hpc-*.md` files in the local
project and reference them from the local project's normal `AGENTS.md`, `CLAUDE.md`, or
other supported instruction mechanism. The remote project may also contain copies for
human reference, for Mode 2 use, or for other remote tools, but do not rely on those
remote copies for Mode 1 discovery.

Agent-specific persistent-instruction mechanisms differ. Verify the mechanism used by
the particular client rather than assuming that `AGENTS.md`, `CLAUDE.md`, remote files,
attachments, or remembered material are loaded automatically.

### Claude Science

Claude Science does not use `AGENTS.md` or `CLAUDE.md` files for persistent project
instructions. For Claude Science, copy the relevant guidance into the project's
**custom instructions** in the project's settings. Those instructions are read at the
start of each session in that project and are the appropriate place for persistent
HPC-use guidance.

Include `AGENTS-claude-science.md` alongside the portable, applicable site,
and isolation guidance when using Claude Science.

Its companion [`CLAUDE-SCIENCE-OPERATIONS.md`](CLAUDE-SCIENCE-OPERATIONS.md)
holds less frequent troubleshooting details. Make it accessible to the agent
and include its actual location with the pasted instructions; it need not be
pasted in full. The general Claude Science file is also usable without HPC.

Claude Science's **Memory** feature is intended for short persistent facts and notes. It
should not be used as a substitute for the applicable agent instruction files.
Copies of the files may still be kept locally or on the HPC system for review and
maintenance, but their presence alone does not cause Claude Science to load them.

See [`CLAUDE-SCIENCE.md`](CLAUDE-SCIENCE.md) for Claude Science-specific setup notes.

## Updates and Local Copies

Files copied into a project are snapshots. Updating the isolation suite does not update
those project copies automatically. After a suite update, review and refresh the copies
used by active projects as appropriate.

If a project intentionally customises one of the files, compare changes rather than
blindly overwriting it. Site-specific instructions should remain separable so that
`AGENTS-hpc-csiro.md` can be replaced by another site's file without rewriting the
general HPC or isolation guidance.

## On-demand blessed-script instructions

Keep the short Blessed Jobs discovery rule from `AGENTS-hpc-isolation.md` in the
agent's active instructions (Claude Science: project Custom Instructions). Each
bundled script has a `SKILL-<script-basename>.md` companion beside it in the
active blessed directory. The installer seeds missing companions and preserves
existing copies; maintain approved scripts and their companions together.
These documents have skill-style front matter and Markdown bodies. Their custom
filenames are not native skill registration: the agent explicitly reads only
the relevant remote companion before invoking a workflow. Do not paste all
companion bodies into project instructions. The legacy example SKILL.md under
namespace-isolation-suite/skills now points to the active companion instead of duplicating usage.
