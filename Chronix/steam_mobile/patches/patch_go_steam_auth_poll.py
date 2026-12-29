#!/usr/bin/env python3
"""Patch the pinned go-steam dependency for resilient Steam Guard polling on Android."""
from pathlib import Path
import shutil
import subprocess
import sys


RETRY_HELPER = r"""
// doAuthRequestWithRetry applies a bounded timeout to each Steam auth HTTP
// request and retries transient network/server failures. VPN routes can briefly
// lose DNS or a Steam API path while the device itself remains online.
func doAuthRequestWithRetry(ctx context.Context, client *http.Client, request *http.Request) (*http.Response, error) {
	boundedClient := *client
	if boundedClient.Timeout <= 0 || boundedClient.Timeout > 20*time.Second {
		boundedClient.Timeout = 20 * time.Second
	}

	var lastErr error
	for attempt := 0; attempt < 4; attempt++ {
		currentRequest := request
		if attempt > 0 {
			currentRequest = request.Clone(ctx)
			if request.Body != nil {
				if request.GetBody == nil {
					return nil, errors.New("Steam auth request body cannot be replayed")
				}
				body, err := request.GetBody()
				if err != nil {
					return nil, errors.Wrap(err, "reopen Steam auth request body")
				}
				currentRequest.Body = body
			}
		}

		response, err := boundedClient.Do(currentRequest)
		if err != nil {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			lastErr = err
		} else {
			retryableStatus := response.StatusCode == http.StatusRequestTimeout ||
				response.StatusCode == http.StatusTooEarly ||
				response.StatusCode == http.StatusTooManyRequests ||
				response.StatusCode >= http.StatusInternalServerError
			if !retryableStatus || attempt == 3 {
				return response, nil
			}
			_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64*1024))
			_ = response.Body.Close()
			lastErr = errors.Errorf("Steam auth endpoint returned HTTP %d", response.StatusCode)
		}

		if attempt == 3 {
			return nil, lastErr
		}
		delay := time.Duration(1<<attempt) * 500 * time.Millisecond
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
	return nil, lastErr
}

"""


def main() -> int:
    project_root = Path(__file__).resolve().parents[1]
    module_copy = project_root / ".go-steam"
    if not module_copy.exists():
        result = subprocess.run(
            ["go", "list", "-m", "-f", "{{.Dir}}", "github.com/paralin/go-steam"],
            check=True,
            capture_output=True,
            text=True,
        )
        module_source = Path(result.stdout.strip())
        if not (module_source / "go.mod").is_file():
            raise SystemExit(f"Unexpected go-steam module directory: {module_source}")
        shutil.copytree(
            module_source,
            module_copy,
            ignore=shutil.ignore_patterns(".git"),
        )

    source = module_copy / "auth_session.go"
    if not source.is_file():
        raise SystemExit(f"go-steam auth source was not found: {source}")

    # The upstream module cache is read-only; CI needs a writable local copy.
    source.chmod(source.stat().st_mode | 0o200)
    content = source.read_text(encoding="utf-8")

    old_attempts = "maxPollAttempts           = 10"
    new_attempts = "maxPollAttempts           = 480"
    if new_attempts not in content:
        if content.count(old_attempts) != 1:
            raise SystemExit(
                "Unexpected go-steam auth_session.go version; "
                "refusing to apply the verified Steam Guard polling patch."
            )
        content = content.replace(old_attempts, new_attempts)

    old_call = "httpResp, err := a.authServiceClient().Do(httpReq)"
    new_call = "httpResp, err := doAuthRequestWithRetry(ctx, a.authServiceClient(), httpReq)"
    if new_call not in content:
        if content.count(old_call) != 1:
            raise SystemExit(
                "Unexpected go-steam auth HTTP call; "
                "refusing to apply the VPN-resilience patch."
            )
        content = content.replace(old_call, new_call)

    if "func doAuthRequestWithRetry(" not in content:
        marker = "func (a *Auth) authServiceCall"
        if content.count(marker) != 1:
            raise SystemExit("Could not locate authServiceCall for retry helper insertion.")
        content = content.replace(marker, RETRY_HELPER + marker)

    source.write_text(content, encoding="utf-8")
    subprocess.run(
        [
            "go",
            "mod",
            "edit",
            "-replace=github.com/paralin/go-steam=./.go-steam",
        ],
        cwd=project_root,
        check=True,
    )
    print(
        "Using a local go-steam copy with 480 Steam Guard polls, "
        "20-second per-request timeout, and bounded network/server retries."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
