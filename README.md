# QR Restaurant Ordering — Preview

This is a browser-testable prototype for a QR restaurant menu. It includes sample menu items, category filters, search, basket, order submission, and a staff-style test-orders view.

## Important
This version is a **frontend demo only**. Test orders are kept in page memory and are not sent to Supabase or a real kitchen. No payments are taken. The database project is separate and will need integration, authentication, and security testing before real use.

## Deploy
The GitHub Actions workflow in `.github/workflows/deploy.yml` publishes the site to GitHub Pages on pushes to `main`. In repository Settings → Pages, set the source to **GitHub Actions** if it is not already enabled.
