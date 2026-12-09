# Lightweight official Ubuntu LTS base image (matches netcat-openbsd & apt ecosystem)
FROM ubuntu:24.04

# Avoid interactive prompts during package installation
ENV DEBIAN_FRONTEND=noninteractive

# Install only required runtime dependencies and clean apt cache in one layer
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        bash \
        cowsay \
        fortune-mod \
        fortunes-min \
        netcat-openbsd && \
    rm -rf /var/lib/apt/lists/*

# Ensure /usr/games (where Debian/Ubuntu installs fortune and cowsay) is in PATH
ENV PATH="/usr/games:${PATH}"

# Set working directory
WORKDIR /app

# Create a dedicated non-root user and group, and grant ownership of /app
RUN groupadd --system wisecow && \
    useradd --system --gid wisecow --home-dir /app --no-create-home wisecow && \
    chown -R wisecow:wisecow /app

# Copy application script and make it executable
COPY --chown=wisecow:wisecow app/wisecow.sh /app/wisecow.sh
RUN chmod +x /app/wisecow.sh

# Switch to non-root user
USER wisecow

# Document the listening port
EXPOSE 4499

# Start Wisecow application
CMD ["./wisecow.sh"]
