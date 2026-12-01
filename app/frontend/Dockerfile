# nginx as an unprivileged user (uid 101) on port 8080.
FROM nginxinc/nginx-unprivileged:1.27-alpine

# At start, the image fills in the ${...} variables of this template from the environment (Cognito settings).
COPY default.conf.template /etc/nginx/templates/default.conf.template
COPY site/ /usr/share/nginx/html/

EXPOSE 8080
