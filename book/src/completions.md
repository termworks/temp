# Shell completions

Generate completion scripts for bash, zsh, or fish:

```sh
temp completions bash
temp completions zsh
temp completions fish
```

To enable them in your shell configuration:

```sh
# bash
eval "$(temp completions bash)"

# zsh
eval "$(temp completions zsh)"

# fish
temp completions fish | source
```
