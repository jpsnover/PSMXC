# Writing error messages

The standard for every error this module raises. It applies to shipped code under `src/**` (not test
doubles). AGENTS.md points here; `/code-review` and the compliance test (`tests/ErrorMessages.Tests.ps1`)
check it.

## Recover before you report

An error is the last resort. First try to:
- **Retry** a transient failure (a timeout, a busy resource) a bounded number of times.
- **Fall back** to another way of getting the result.
- **Accept partial results** when the rest still has value.

Fail closed where the rules demand it (AGENTS.md): recovery never means an uncontained launch or trusting
container input.

## When you can't recover, say four things

1. **Goal** — what was being attempted.
2. **Problem** — what went wrong, with the **actual values** (path, id, status code), never a vague "failed".
3. **Location** — the function and file. In this module that lives in the **exception and the stack trace**,
   which PowerShell carries automatically (`ScriptStackTrace`, `InvocationInfo`). **Do not** paste `C:\...\File.cs`
   into a user-facing message. An internal/diagnostic exception may name the method in its message.
4. **Next steps** — specific, ordered, concrete: a command to run, a setting to check, a file to look at.
   Never "try again" or "contact support". For a policy refusal the next step is to fix the named field, so
   **name the field** (the TargetObject already carries the policy).

## How that maps onto our types

Our central error is `MxcException(errorId, message, field, policy, inner)` (`src/Contracts/Common.cs`), turned
into an `ErrorRecord` by each cmdlet base (e.g. `RuntimeCmdlet.ToErrorRecord`): ErrorId, `SecurityError`,
TargetObject = the policy, and the field surfaced through `ErrorDetails`.

- **Goal + Problem** → the exception `message`, with the real values interpolated.
- **Location** → the exception itself + `ScriptStackTrace`; nothing to add to the message.
- **Next steps** → the message tail or `ErrorRecord.ErrorDetails.RecommendedAction`; for refusals, the `field`.
- **ErrorId** → required and stable; it is the contract tests and users match on. Never blank, never reworded
  per call site.
- **Keep the original** → pass the caught exception as `inner:` so the stack and cause survive.

```csharp
// Good: goal + problem with values, stable id, field named, cause kept.
catch (IOException e)
{
    throw new MxcException(
        "MxcPolicyStoreUnreadable",
        $"Reading the policy store failed: '{path}' could not be opened. " +
        $"Check the folder exists and you can read it, then run Get-MxcPolicy again.",
        field: null, policy: null, inner: e);
}
```

## Rules (the compliance test enforces the mechanical ones)

- **No bare message.** No `throw new Exception("...")` / `throw new Exception($"...")` and no bare-string
  `WriteError`/`ThrowTerminatingError`. Throw a typed exception (`MxcException` or a specific framework
  exception) with an ErrorId on the record.
- **Every `ThrowTerminatingError`/`WriteError`/`new ErrorRecord` has a non-empty ErrorId.**
- **No silent swallow.** No empty `catch { }` and no `catch` that drops the error without handling or rethrowing.
- **Wrap, don't lose.** When you catch and rethrow a different error, pass the caught one as `inner`/
  `innerException`. Never discard the stack.
- **Fallbacks log a WARN** (`WriteWarning` / `Write-Warning`) that names which fallback was taken and why, with
  the details that triggered it.
- **Batch work reports a summary.** When processing many items, catch per item, carry on, and report a summary
  of the failures at the end (which items, why) — do not stop on the first, and do not hide the rest.
- **No secrets.** Never put a password, API key, token or other credential in an error or a log. Redact.

## What the compliance test checks

`tests/ErrorMessages.Tests.ps1` scans `src/**/*.cs` (excluding `**/tests/**`) for the unambiguous structural
rules: empty catch blocks, `throw new Exception(` with a literal/interpolated string, `ThrowTerminatingError`/
`new ErrorRecord` with an empty or missing ErrorId, and obvious secret literals in messages. The content rules
(the four parts, actionable next steps) are a review responsibility, not something a scanner can judge.

## Scope and ownership

Shipped code under `src/**`. Each component owns and fixes the error sites in its own files; Contracts' shared
error type and the compliance test are PSMCX's. A rule that can't be met (e.g. a framework API that throws its
own un-ided exception) is reported on the ticket with the reason, not silently skipped.
