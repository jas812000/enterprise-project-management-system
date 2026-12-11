# EPMS frontend

Requires Node.js 24 and npm. From this directory run `npm ci`, `npm run dev`, `npm test`, `npm run lint`, `npm run typecheck` and `npm run build`.

Vite listens on loopback. Copy `.env.example` to `.env.local` if a different local Spring Boot port is needed. The development proxy forwards relative `/api` paths; production hosting must provide equivalent same-origin routing. The API client retrieves a fresh CSRF token before each mutation, never retries writes and uses server-managed session cookies. The initial UI checks connectivity without displaying credentials or tokens. Authentication and business screens are not implemented yet.
