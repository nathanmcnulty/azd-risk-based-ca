# Publish a source release

After testing the change and merging the version bump in `azure.yaml`, run
**Publish solution** on protected main. Describe the changes and select
their impact. Select review for breaking or uncertain changes.

The workflow creates a stable GitHub Release at the tested revision. Its
`azd-solution-update.json` asset describes the transition from the previous
stable version. Major changes require review. Permission and configuration
file changes flag additional review even if the selected impact was routine.
Older installations without a direct transition need manual review.

This source-only path uses GitHub's source archives. No local tag signing,
separate archive or deployment credentials are required. Existing releases
remain unchanged. Publishing never runs Azure commands.
