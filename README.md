# venule-test

Runs your tests from [Venule](https://github.com/venule-editor/venule) and marks the lines that failed.

```sh
ven plugin add venule-editor/venule-plugin-test
```

| Keys | What they do |
| --- | --- |
| `Space a t` | run the test under the cursor |
| `Space a T` | run the tests of this file |
| `Space a A` | run all tests of the project |
| `Space a r` | run the last ones again, from any file |
| `]d`, `Space d` | go to the next failure, list all of them |
| `Space o` | the whole output of the last run |

| Files | Tests run with |
| --- | --- |
| JavaScript, TypeScript | Vitest or Jest, from `node_modules` here or in a folder above |
| Python | pytest, from `.venv` or `venv` if it is there |
| Go | `go test` |
| Rust | `cargo test` |

For PHP, [venule-plugin-php](https://github.com/venule-editor/venule-plugin-php) does the same with Pest and PHPUnit, on the same keys. Both can be installed.

It needs a Venule with snippets (`:snippets`), because older ones do not know commands for the endings of files.

## Work on it

```sh
ven plugin add ~/code/venule-plugin-test     # links your folder
ven plugin test ~/code/venule-plugin-test    # runs its tests, no other programs needed
```
