export function routeStderr(line, output = console) {
  if (line.startsWith("Facet warning:")) output.warn(line);
  else output.error(line);
}
