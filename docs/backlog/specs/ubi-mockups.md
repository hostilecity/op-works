# UBI-MOCKUPS: mockups for images and OS across the console

Implementation details for the GitHub issue with this key. Requirements: FR-8.1, FR-8.5, FR-8.6, FR-8.7. Decision: [ADR 0020](../../decisions/0020-image-families-ubuntu-2604.md).

One view across OS families. Built alongside this spec, in the same pull request (AGENTS.md: mockups come first).

## Screens

- **`images.html`: one page for every family.**
  - **Summary.** A card per family shows its default image and how old it is, its last build's result, the next scheduled build, its support end, and a Build now button for that family.
  - **Builds.** One table for all families, newest first, with a Family column and filter chips (All, Debian 13, Ubuntu 26.04). A promoted image is badged "Default" within its own family, so each family has exactly one default.
  - **A build's panel** shows the gates, including Baseline, and the facts recorded: for Ubuntu, the point release and that the SHA256SUMS signature verified.
- **`request.html`: the OS comes first.** One card per enabled family shows its label, its default image and that image's age, and when its support ends. A card that can't be chosen is greyed out, with the reason (no promoted image yet, support ended, or disabled).
  - The Services list marks roles that aren't available on the chosen OS.
  - The fleet agent checkbox is unavailable on Ubuntu, with the reason: "The fleet agent supports Ubuntu 26.04 from release X; op-works pins Y."
- **`instances.html`: an OS column, and OS filter chips** beside the existing ones. Hand-built VMs that the console can't place in a family show "Unknown". The sample adds an Ubuntu VM.
- **`instance.html`: the Details card** shows the OS (family label), its image and the family's support end. A resize form states that the OS can't change there.

## Edge cases shown

- A family with no promoted image yet (Ubuntu before its first promotion).
- A family that is enabled but whose last build failed. Its default stays in place, and the card says so.
- A family past its support end. It can't be requested, and its existing VMs show a warning on Instances.
- Phone width: the family cards stack, and the builds table scrolls.

## Test notes

Desktop (1400 px) and phone (390 px) screenshots of each changed page, on the `pr-screenshots` branch.
