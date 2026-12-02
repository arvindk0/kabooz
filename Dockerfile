FROM ruby:3.3-slim

WORKDIR /app
COPY server.rb ./
COPY lib ./lib
COPY public ./public

ENV HOST=0.0.0.0
ENV PORT=3000
EXPOSE 3000

CMD ["ruby", "server.rb"]
