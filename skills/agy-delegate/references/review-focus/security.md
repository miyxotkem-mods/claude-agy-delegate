## Security (category: security)
- Injection: SQL/NoSQL, shell commands, path traversal, template/HTML (XSS), SSRF, deserialization of untrusted data.
- AuthN/AuthZ: missing or bypassable checks, IDOR (acting on another user's object by id), privilege escalation, CSRF.
- Secrets and data: credentials or tokens in code, logs or errors; sensitive data in URLs or logs; weak crypto, homemade crypto, predictable randomness for tokens.
- Input handling: missing validation or limits (size, rate, type), unsafe file uploads, regex that can blow up (ReDoS).
- Dependencies or config added that widen exposure (CORS *, debug on, permissive defaults).
Rate severity by what an attacker gets, and say how it would be exploited in `problem`.
