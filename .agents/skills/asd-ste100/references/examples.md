# Technical examples

These are original illustrative rewrites. They demonstrate the intended explanation style. They have not been checked against the complete Issue 9 dictionary.

## Kubernetes ingress

Before: The ingress controller essentially acts as a centralized entry point that facilitates hostname-based routing of incoming requests to the appropriate backend services.

After: The ingress controller receives HTTP requests. It uses the host name in each request to select a service. The service sends the request to a pod.

This describes a common configuration, not every ingress implementation.

## Database connection error

Before: The application is experiencing intermittent connectivity issues potentially attributable to exhaustion of the available connection pool.

After: The application cannot always connect to the database. The connection pool can be full. Examine the number of active connections to verify this possible cause.

## Linux troubleshooting

1. Check the status of the service.

   ```sh
   systemctl status nginx
   ```

2. Read the log messages for the service.

   ```sh
   journalctl -u nginx -n 50
   ```

3. Use the error messages to identify the cause of the problem.

Do not change the commands to make their syntax conform to STE.

## Technical uncertainty

Before: The firewall is definitely the culprit because the connection times out.

After: The connection times out. A firewall rule can cause this problem. A routing problem can also cause this problem. Examine the network traffic to find the cause.
