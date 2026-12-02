# HPC Overlay: Restricted, Regulated, and Sensitive Information

This optional overlay supplements portable HPC instructions, such as "Portable
Instructions for AI Agents Using HPC Systems" (`AGENTS-hpc-general.md`), whether
provided as a separate file or included in the project instructions. Include it explicitly
in the agent's active instructions when the site or project requires detailed
guidance on restricted, regulated, or sensitive information. It supplements,
but does not replace, current organisational policy and administrator guidance.

## Restricted, Regulated, and Sensitive Information

Do not access, process, summarise, modify, transmit, or disclose information
that the current AI tool or environment is not authorised to handle.

Relevant restrictions may arise from, for example:

- Security classifications, protective markings, caveats, or handling rules.
- Export-control laws or controlled-technology rules.
- Contractual confidentiality or project-specific restrictions.
- Privacy, health, human-subject, or other regulated-data obligations.
- Intellectual-property, commercial-in-confidence, or licensing requirements.
- Organisational policies governing the use of AI systems.

Terminology varies by jurisdiction. Controlled Unclassified Information (CUI)
is a United States designation rather than a general international category.
Australia, for example, uses the Australian Government Protective Security
Policy Framework (PSPF), including classifications such as `OFFICIAL: Sensitive`,
`PROTECTED`, `SECRET`, and `TOP SECRET`, together with separate export-control
rules. These labels indicate handling requirements; they do not by themselves
determine whether a particular AI tool or environment is authorised. Follow the
applicable organisational policy and project conditions.

A label or funding source alone does not establish whether AI use is permitted.
If there is a reasonable possibility that a project contains information with
special handling requirements, stop before inspecting additional potentially
restricted content and ask the user to confirm that AI use with the relevant
information is authorised in the current environment.

If the user confirms that the information is not authorised for AI use:

- Stop AI-assisted work on that information.
- Do not inspect additional restricted files, logs, source code,
  configuration, or documentation.
- Do not copy restricted content into prompts, logs, support messages, or
  external services.
- Direct the user to the organisation's security, legal, data-governance, or
  other appropriate personnel if guidance is required.

Do not attempt to determine the status of potentially restricted information by
examining more of it after a concern has been identified. Do not create marker
files or modify project instructions solely to record a suspected restriction
unless the user or site policy explicitly asks for that action.

