FROM node:24-alpine AS builder

WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

COPY . .
RUN npm test && npm run build

FROM nginx:stable-alpine

# Scoped project label for cleanup
LABEL project="samnet-wg"

COPY --from=builder /app/dist /usr/share/nginx/html
COPY nginx-app.conf /etc/nginx/samnet/app.conf
COPY nginx-lan.conf /etc/nginx/samnet/lan.conf
COPY nginx-https.conf /etc/nginx/samnet/https.conf
COPY 40-select-config.sh /docker-entrypoint.d/40-select-config.sh
RUN chmod +x /docker-entrypoint.d/40-select-config.sh

# Host network: listens on UI_PORT (80 and 443 in HTTPS mode), talks to the API on 127.0.0.1
EXPOSE 80 443
CMD ["nginx", "-g", "daemon off;"]
