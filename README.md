# Pagecord CLI

Publish local Markdown and HTML files to [Pagecord](https://pagecord.com).

## Install

```bash
gem install pagecord-cli
```

Needs Ruby 3.2 or newer. The Ruby that ships with macOS is too old, so:

- **macOS**: `brew install ruby`, or a version manager like [mise](https://mise.jdx.dev)
- **Windows**: [RubyInstaller](https://rubyinstaller.org)
- **Linux**: your package manager, if it offers 3.2 or newer; otherwise [mise](https://mise.jdx.dev)

## Login

Generate an API key from **Settings > API** in Pagecord, then save it locally:

```bash
pagecord login myblog
```

The name should be your Pagecord subdomain. The API key is stored in
`~/.pagecord.yml`.

For local testing there is an undocumented `--base-url` option:

```bash
pagecord login myblog --base-url http://api.localhost:3000
```

## Publishing

Publish a file:

```bash
pagecord publish hello.md
```

Save or update a draft:

```bash
pagecord draft notes/idea.md
```

The first publish creates a post and writes Pagecord metadata back into the
file. Later publishes update the same post.

See configured blogs:

```bash
pagecord blog list
```

Remove a saved blog:

```bash
pagecord logout myblog
```

## Posts and pages

Read and change posts directly, without a local file:

```bash
pagecord post list                  # published posts, newest first
pagecord post list --drafts
pagecord post show TOKEN            # fields, then the HTML content
pagecord post update TOKEN --content-file post.html --status draft
pagecord post create --title "Hello" --content-file hello.md
pagecord post delete TOKEN          # add --permanent to skip the bin
```

`pagecord page` takes the same commands. Lists are paged 15 at a time; pass
`--page N` for more. `--content-file` sends Markdown when the file ends `.md`,
and HTML otherwise. Every file you pass must be saved as UTF-8. Other flags:
`--title`, `--status draft|published`, `--slug`, `--published-at`, `--tags`,
`--canonical-url`, `--link-url` (posts only), `--locale` and
`--hidden`/`--no-hidden`. `--json` prints the full response.

## Agent skill

The gem includes a skill that teaches coding agents such as Claude Code to use
the CLI:

```bash
pagecord skill              # print it
pagecord skill install      # install it for your agents
```

`install` writes it to `~/.agents/skills/pagecord` and links it into
`~/.claude/skills`. Run it again after upgrading the gem.

## Choosing a blog

With one blog configured, every command uses it. With several, set a default
once:

```bash
pagecord blog use myblog
```

or name the blog on the command line:

```bash
pagecord appearance show --blog myblog
```

`--blog` wins over the `PAGECORD_BLOG` environment variable, which wins over
the default. `publish`, `draft` and `logout` also take the subdomain as a
trailing argument, which wins over all three:

```bash
pagecord publish hello.md myblog
```

## Appearance

```bash
pagecord appearance show
pagecord appearance update --theme sand --font serif
```

Fields: `--theme`, `--font`, `--width`, `--layout`, the six
`--custom-theme-*` colours, and `--show-branding true|false`.

## Custom code

```bash
pagecord custom-code show --css > blog.css
pagecord custom-code update --css blog.css
```

`--css`, `--footer-html`, `--head-html` and `--body-html` each take the path to
a file holding that content, so you can keep all of it under version control:

```bash
pagecord custom-code update --css blog.css --footer-html footer.html
```

There is also `--enabled true|false` to switch your head and body code off
without deleting it.

`custom-code show` prints JSON, or the raw field when you name one, so
redirecting it to a file round-trips.

## Global options

Accepted by every command, before or after the command name:

```bash
--blog SUBDOMAIN   # which blog to act on
--json             # machine-readable output
--quiet            # suppress confirmation messages
```

## Publish options

`publish` and `draft` accept:

```bash
--title TITLE
--slug SLUG
--published-at TIME
--tags TAGS
--canonical-url URL
--link-url URL
--hidden
--locale LOCALE
```

## Front Matter

Markdown files can include Pagecord-compatible front matter:

```yaml
---
title: My Post
slug: my-post
tags:
  - ruby
  - cli
published_at: 2026-01-02T03:04:05Z
canonical_url: https://example.com/original
link_url: https://example.com/an-article
hidden: false
locale: en
---
```

`link_url` makes it a link post: the title links to that address. Use
`--link-url ""` to turn a link post back into a normal post.

If `title` is omitted, the CLI uses the filename. Use `title:` or
`title: ""` to publish without a title.

After publishing, the CLI manages the same front matter fields as the Obsidian
plugin:

```yaml
pagecord_token: 65b82933
pagecord_blog_fingerprint: c92376aeb770
pagecord_attachments:
status: published
```

`pagecord_token` links the file to the remote post. Delete it if you want the
next publish to create a new post.

## Images

Markdown image references to local files are uploaded to Pagecord and sent as
Action Text attachments:

```markdown
![Alt text](photo.jpg)
![Alt text](my photo.jpg "A caption")
![[photo.jpg]]
```

The alt text and an optional quoted caption go onto the image. Filenames can
contain spaces.

Supported local image types are JPEG, PNG, GIF, and WebP. External image URLs
and HTML `<img>` tags are left alone.

## Development

```bash
rake test
ruby -Ilib bin/pagecord help
gem build pagecord-cli.gemspec
```
