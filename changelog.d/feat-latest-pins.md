### Added
- `scripts/pin-latest.sh` resolves each sibling's latest released version at run time, checks every pin for staleness, and updates SIBLING_PINS.txt and bundle pins.
- A scheduled `latest-pins` workflow keeps pins current and opens a draft pull request for safe updates.
### Changed
- DiskJockey's release workflow resolves the latest sibling and tool versions at release time and records them beside the release run.
- Pins in SIBLING_PINS.txt and bundle manifests/locks name the latest released versions where the latest releases resolve together on one rust-fs-core.
- AGENTS.md carries the agent-core v11 shared block that the pinned rust-fs-core v0.7.2 check requires.
### Fixed
- The updated bundle manifests enable their drivers' and image readers' `ffi` feature so the C ABI symbols the extensions link are compiled.
