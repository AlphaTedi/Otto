# Release notes

One file per release, named after its tag: `release-notes/v1.77.1.md`.
`Scripts/release.sh` uses it, when it exists, for two things:

- **The GitHub release's text** — everything after the `---` line.
- **The featured banner in the notch** — the optional header lines above `---`:

  ```
  featured-title: New AI features with Otto
  featured-subtitle: Talk to it, dictate anywhere, meeting notes
  featured-video: https://…/clip.mp4        (optional; else the built-in AI scene)
  ---
  ```

  They go into the appcast item as `<otto:featuredTitle>` etc. The banner is
  drawn by the copy the person already has installed, so a release is shown
  featured only to copies that read these fields (1.77.1 and later).

Without a file the release gets GitHub's generated notes and the plain banner.
