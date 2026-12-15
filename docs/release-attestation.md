# Verify a source release

The [release workflow](../.github/workflows/release-attestation.yml) stages one
source archive, `azd-risk-based-ca-<tag>.tar.gz`, and generates GitHub SLSA
provenance for its bytes. It uses the tracked tree of the verified commit, a
stable archive prefix and gzip without a filename or timestamp. The historical
lightweight `v1.0.0` remains outside this workflow.

## Before the first qualifying release

- Have the owner appoint primary and backup human signers, a signing-key
  custodian, a ruleset owner, a workflow owner and independent reviewer, and a
  separate publisher and backup. Record approved GitHub accounts and
  fingerprints, key validity and revocation procedures, and individual
  hardware-backed custody. Use a signing format GitHub verifies for annotated
  tags. Keep private keys outside Actions.
- Read back active rules for the exact future tag. Restrict creation to the
  approved signers and block update and deletion. Check effective bypass
  membership and any inherited rules. A tag-creation exception must confer no
  standing rewrite or deletion authority. The repository owner must resolve
  broad bypass or explicitly approve a narrowly scoped, audited emergency
  authority before rollout. The Actions protected-ref signal only establishes
  that some protection applies. When GitHub reports a peeled commit in the
  push event, that value alone cannot distinguish two signed tag objects
  targeting the same commit. Effective rules and the independently recorded
  tag object ID are required.
- Independently review the intended commit and workflow on protected default
  branch history, approval and expected tag, permissions and action pins.
  Inspect the tracked archive inventory for credentials, tenant values and
  private deployment output. Record the approved workflow path and revision
  before the tag is created. A tag push runs the workflow from the tagged tree.
- After source review and separate release authorization, the approved signer
  signs and creates the exact new annotated version tag for that commit. Use
  a single tag push from the approved human identity. The workflow accepts
  flat version tags beginning with `v` followed by an ASCII alphanumeric
  character, with only ASCII alphanumerics, dots, underscores or hyphens
  thereafter, subject to Git ref validation.
- Confirm the first authorized run receives the protected tag creation event,
  checks out the actual tag object, and yields verifiable provenance and an
  uploaded archive. Confirm GitHub Actions and artifact attestations are
  available under the repository's current visibility and policy.

## Verify before publication or consumption

Compare the live exact `refs/tags/<tag>` against the independently recorded
tag object ID. Require an annotated tag whose name matches and whose direct
target is the approved commit. Check GitHub's verification of that specific
tag object. Independently validate its signature and approved key fingerprint
against the current trust record and confirm the tag creation actor was
authorized. GitHub verification does not establish release-signer approval.

Download the artifact from the successful tag run and extract the inner
`.tar.gz` from the Actions upload ZIP. Use a current GitHub CLI with the flags
below. Set `tag` and `commit` from the independent release approval, and
`archive` to the inner archive's path. The same approved commit supplies the
workflow revision and the source tree.

```bash
gh attestation verify "$archive" \
  --hostname github.com \
  --repo nathanmcnulty/azd-risk-based-ca \
  --signer-workflow nathanmcnulty/azd-risk-based-ca/.github/workflows/release-attestation.yml \
  --signer-digest "$commit" \
  --source-digest "$commit" \
  --source-ref "refs/tags/$tag" \
  --predicate-type https://slsa.dev/provenance/v1 \
  --cert-oidc-issuer https://token.actions.githubusercontent.com \
  --deny-self-hosted-runners
```

The CLI hashes the supplied file and checks the subject digest and signed
certificate claims. Stop on any missing or mismatched tag, signer approval,
workflow revision, ref, commit, digest, predicate or trust evidence. A failed
or skipped run, failed upload after attestation, expired artifact, or missing
attestation is incomplete. GitHub-generated source downloads and the Actions
ZIP are separate files with different digests. Use the inner archive exactly
as verified. Recheck the tag, rules and file digest before approving
publication, and retain the tag object ID, commit, signer fingerprint,
workflow run and attempt, archive SHA-256, and verification result. Any
changed bytes require verification again. Any additional distribution format
requires its own reviewed contract and provenance.

The workflow rejects lightweight tags, unsigned or unverified tag objects,
tag/ref or event mismatches, and commits outside the default-branch history.
An API, checkout or attestation failure stops the run. Investigate unexpected
tag state before retrying. If the tag or signed commit is wrong, hold the
release and seek approval for a new version through the normal process.
