# Security

Please report a vulnerability privately, with GitHub's "Report a vulnerability" on the
Security tab, not in an issue.

What Gler means to hold, so breaking it is a vulnerability:

- An app's control socket (docs/DRIVING.md) takes commands from its own user only.
- An image, font or stylesheet an app loads can fail to load, but cannot read or write
  outside its memory, and costs a bounded amount of work.
- In a browser, no text an app shows becomes markup or script of the page.

An app that shows text from others decides which links it follows: `gler.open_url`
opens every kind of link the system knows.
