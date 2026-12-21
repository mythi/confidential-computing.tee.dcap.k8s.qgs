---
name: test-staged-operator
description: Verify and test the staged Intel TDX DCAP Operator bundle on OpenShift (digest checks, fresh install, and upgrade from the certified release).
disable-model-invocation: true
---

# Verify and test the staged operator on OpenShift

Interpret `$ARGUMENTS` as whitespace-separated `key=value` inputs, splitting each token at the first `=` only. Do not treat them as shell code. Reject unknown or duplicate keys. Require `version`; accept `X.Y.Z` or `vX.Y.Z`, normalize to `X.Y.Z` for the evidence directory, and use `vX.Y.Z` for image tags. Never infer the version from the Makefile default. For values containing spaces, ask for the value separately.

| Input | Required |
| --- | --- |
| `version` | Yes. |
| `staging_registry` | Yes; e.g. `quay.io/example-org`. The candidate bundle and workload images must already be pushed there (see the [staging Make targets](../../../bin/operator/README.md#preparing-for-openshift-certification)). |
| `kubeconfig`, `namespace` | Yes; path to a kubeconfig for the test cluster and a dedicated test namespace. Both fresh install and upgrade run in order. |
| `context` | Only if the supplied kubeconfig has multiple contexts. |
| `node_selector` | Optional; one extra Kubernetes label equality, e.g. `node_selector=kubernetes.io/hostname=worker-1`. The SGX selector is always retained. |
| `baseline_bundle` | Optional; pullable digest reference for the exact published certified bundle. If omitted, resolve it from the Marketplace catalog; ask for it if it cannot be resolved. |

Ask for missing inputs. Failed checks are not permission to switch registries or clusters. Don't read, print, persist, or pass secret values as arguments. Use existing Podman authentication and kubeconfig. Use supported versions of Podman, Skopeo, `oc`, `opm`, and Operator SDK; don't auto-install or upgrade them. Building, pushing, Preflight, submission, publication, and the catalog PR are outside this skill.

Keep non-secret evidence in `bin/operator/.local/cert/<version>/test.txt`: the digest verification, both cluster test results, cleanup from the same run, and the tool versions used. Never treat evidence for a different registry or set of digests as current.

Example: `/test-staged-operator version=v0.28.0 staging_registry=quay.io/example-org kubeconfig=/path/to/test.kubeconfig namespace=tdx-cert-test`.

To restrict both rounds to a known-good node, append `node_selector=kubernetes.io/hostname=worker-1`.

At the start of the run, replace any prior `test.txt` for this version with `result=in-progress`. On failure, record `result=blocked` or `result=failed` and the reason. Only after both lifecycle rounds and both cleanups pass, write the following header to `test.txt`, in this order, followed by the detailed evidence. `make preflight PREFLIGHT_MODE=publish` checks this header against the staged digests.

```text
result=passed
bundle=<candidate-bundle-digest-reference>
operator=<candidate-operator-digest-reference>
qgs=<candidate-qgs-digest-reference>
```

Testing does not require passing Preflight reports. Resolve `<staging-registry>/intel-tdx-dcap-operator-bundle:v<version>` to a registry digest with `skopeo inspect --format '{{.Digest}}' docker://<tagged-bundle>`. Use the resulting `<bundle-repository>@<digest>` for all subsequent pulls and cluster commands. Stop if the image is unavailable or the digest is invalid.

Inspect the CSV from that exact bundle before deploying. For example, pull the digest reference with Podman, create a temporary container with `/unused` as its command (do not start it), and use `podman cp` to copy `/manifests` out. Remove the container and temporary files when done. Verify the CSV is for the expected package and version. Require the operator deployment image and `RELATED_IMAGE_QGS` to be pinned to valid `sha256` digests in their expected staging repositories and to match the corresponding entries in `spec.relatedImages`.

Resolve `<staging-registry>/intel-tdx-dcap-operator:v<version>` and `<staging-registry>/intel-tdx-qgs:v<version>` with the same Skopeo digest lookup. For each image, compare the tag's digest with the digest pinned in the CSV. If either tag is unavailable or differs, record the blocker (including both digests for a mismatch) in `test.txt` and stop before making any cluster changes. Use the tags only for this check; deploy the resolved bundle by digest and leave its pinned image references unchanged. Record the checked tags and matching digest references in `test.txt`.

Resolve the supplied kubeconfig path and list its context names with `oc --kubeconfig <path> config get-contexts -o name`. Use the sole context if there is only one; if there are several, require `context=` and verify it exists. Stop if the file is unreadable, has no contexts, or doesn't contain the named context. Do not fall back to the default kubeconfig.

If the selected context is not already current in the supplied file, create a private temporary kubeconfig for the SDK commands with `oc --kubeconfig <path> --context <selected> config view --minify --flatten --raw`, redirecting directly to a mode-0600 file without logging its contents. Verify the resulting current context and remove the temporary file when done. Never edit the supplied or default kubeconfig.

Pass `--kubeconfig <verified-path>` explicitly to both `oc` and Operator SDK. Before making any cluster changes, show the selected context, the API server from `oc --kubeconfig <verified-path> whoami --show-server`, and the namespace. Stop if the target cannot be verified as the intended test environment. Verify OLM is available and arrange least-privilege cluster pull access for private images. Never target a production cluster or install OLM as a side effect.

If `node_selector` is provided, validate it as one Kubernetes label `key=value` with a non-empty value. Reject an SGX key duplicate, additional expressions, or invalid label syntax. Append the literal entry to the Online fixture's `spec.nodeSelector` list without changing the source file. Before creating the namespace or deploying, use `oc --kubeconfig <verified-path> get nodes -l <combined-selector>` with the fixture's selectors joined by commas. Stop if no Ready eligible node matches. Use the same fixture in both rounds and verify that QGS pods run only on matching nodes. Record the effective selector, matching nodes, and actual QGS placement in `test.txt`. If omitted, use the fixture unchanged.

Run both tests automatically in this order:

1. **Verify the certified baseline and prepare the namespace.** Look for Subscriptions for `intel-tdx-dcap-operator` and its owning CSVs across the cluster, plus leftover test resources if the specified namespace exists. Stop if a prior installation or conflicting leftovers exist; do not uninstall anything that predates this run. Use the `certified-operators` source in `openshift-marketplace` only to identify the certified channel head for the candidate's default channel (`stable` for this operator). If resolving the bundle automatically, render the source's catalog content image locally with `opm render` and look up the `olm.bundle` image for the verified package and channel-head CSV. Use the CatalogSource's `.spec.image` or the content-extraction init container's image digest, not a separate gRPC serving image. If `baseline_bundle=` was supplied, verify its provenance against published catalog or release metadata. Require the exact certified artifact, pinned to a digest and pullable by the host and cluster. Inspect its bundle package, channel, and CSV version; the version must be older than the candidate. Do not rebuild the baseline or substitute a staging image. Record the baseline CSV and bundle digest. If the baseline cannot be verified, stop before deploying. Once these checks pass, if the namespace lookup returned `NotFound`, run `oc --kubeconfig <verified-path> create namespace <namespace>`. Do not treat other lookup errors as absence. Verify the namespace is `Active` before deploying and preserve it during cleanup.
2. **Fresh install and remove.** Run `operator-sdk run bundle <candidate-digest-ref> --kubeconfig <verified-path> --namespace <namespace> --install-mode OwnNamespace`. Verify the candidate CSV and QGS workload as described below, then uninstall it and wait until the test Subscription, CSV, deployment, and temporary catalog are gone before proceeding.
3. **Install the certified bundle and upgrade.** Run `operator-sdk run bundle <baseline-digest-ref> --kubeconfig <verified-path> --namespace <namespace> --install-mode OwnNamespace`. Let SDK create its temporary catalog from that bundle alone. Do not pass the Marketplace index as `--index-image`, copy its CatalogSource, or subscribe to it for this test. Confirm the baseline CSV and Online workload are healthy. Keep the same test QGS resource through the upgrade. Verify that the Subscription references only the SDK-created catalog in the test namespace, then run `operator-sdk run bundle-upgrade <candidate-digest-ref> --kubeconfig <verified-path> --namespace <namespace>`. Verify that the same Subscription now reports the candidate CSV installed and that the same QGS resource still reconciles.
4. **Remove the upgraded installation.** Clean up and verify removal as after the fresh install. Record both test results, baseline and candidate CSVs and bundle digests, the candidate workload digest references, target, and cleanup status in `test.txt`. Mark the run as passed only when both tests and both cleanups succeed.

**Online operator lifecycle checks:** Run these on the fresh candidate install, on the certified baseline before upgrading, and on the candidate after upgrading. This skill tests reconciliation and workload readiness, not quote generation or attestation. Create the cluster-scoped singleton `TdxQuoteGenerationService` named `intel-tdx-dcap` from [`online-mode.yaml`](../../../bin/operator/deployment/samples/online-mode.yaml) for each round. Verify the name is unused before creating it and track its UID. Its workloads run in the operator's test namespace. Keep the same resource through the upgrade. Use eligible TDX/SGX nodes with access to Intel PCS. If needed, use an existing test PCS API key Secret by name; never print its contents.

- Use `oc --kubeconfig <verified-path> get tdxquotegenerationservice <test-name> -o json` to verify `spec.platformRegistration.Online` is set and `Ready=True` reflects the current generation. Verify the expected CSV is `Succeeded`, the operator and registrar deployments are available, and the QGS DaemonSet has ready pods on eligible nodes. For the fresh and upgraded candidate, verify the operator and QGS workload specs use the digest references checked before deployment. A zero-node rollout is not a pass.
- Check the test namespace events and the operator, registrar, and QGS pod logs (including the `platform-registration` init container and `pck-certs-watcher`) for each test step. Check prior container logs if any restarted. Require no errors related to reconciliation, image pulls, startup, PCS registration, or certificate provisioning. Capture relevant diagnostics before cleanup, without storing credentials.
- Report missing hardware, PCS access, or certificates that prevent Online readiness as blockers. Record the Online resource status, workload readiness, and log checks for each step in `test.txt`.

The SDK upgrade uses a temporary catalog and does not prove that the published catalog offers the upgrade edge; verify that separately without inventing `replaces`, `skips`, or `skipRange`.

Track the exact resources created by each test round. Before each cleanup, recheck the context, API server, and namespace. Clean up in this order:

1. Delete the round's `TdxQuoteGenerationService` while the operator is still running. Wait for the CR, its QGS DaemonSet, and its registrar Deployment to disappear. If any remain, capture diagnostics and report a cleanup failure; don't strip finalizers, force-delete workloads, or uninstall the controller out from under a terminating CR.
2. Delete the test Subscription first to prevent reinstall, then its CSVs to uninstall the operator. Wait for the controller Deployment to disappear. Remove the run's temporary CatalogSource and associated test resources, including the OperatorGroup only if the run created it.

Preserve the CRD, namespace, shared Marketplace resources, and anything that predates the run. Verify cleanup before advancing to the next round or marking the test passed. On failure, capture diagnostics, attempt the same scoped cleanup, and report any leftovers.

## References

- [Repository bundle generation](../../../bin/operator/README.md#olm-bundle)
- [Operator SDK OLM testing](https://sdk.operatorframework.io/docs/olm-integration/testing-deployment/)
