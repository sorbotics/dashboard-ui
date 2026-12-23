import { type AnnotationQuery, type AnnotationSupport } from '@grafana/data';

import { type InfluxQuery, type InfluxQueryTag } from './types';

type LegacyAnnotation = {
  query?: string;
  queryType?: string;
  fromAnnotations?: boolean;
  tagsColumn?: string;
  textColumn?: string;
  timeEndColumn?: string;
  titleColumn?: string;
  name?: string;
  target?: {
    limit?: string | number | undefined;
    matchAny?: boolean;
    tags?: InfluxQueryTag[];
    type?: string;
  };
};

// this becomes the target in the migrated annotations
const migrateLegacyAnnotation = (json: LegacyAnnotation) => {
  // eslint-ignore-next-line
  const target: InfluxQuery = {
    refId: '',
    query: json.query ?? '',
    queryType: 'tags',
    fromAnnotations: true,
    tagsColumn: json.tagsColumn ?? '',
    textColumn: json.textColumn ?? '',
    timeEndColumn: json.timeEndColumn ?? '',
    titleColumn: json.titleColumn ?? '',
    name: json.name ?? '',
  };

  // handle json target fields
  if (json.target && json.target.limit) {
    target.limit = json.target.limit;
  }

  if (json.target && json.target.matchAny) {
    target.matchAny = json.target.matchAny;
  }

  if (json.target && json.target.tags) {
    target.tags = json.target.tags;
  }

  if (json.target && json.target.type) {
    target.type = json.target.type;
  }

  return target;
};

export const prepareAnnotation: AnnotationSupport<InfluxQuery, AnnotationQuery<InfluxQuery>>['prepareAnnotation'] = (
  json
) => {
  // Legacy annotations can have a query and no target at all; without a target they never run.
  if ((json.target || json.query) && !json.target?.query) {
    json.target = migrateLegacyAnnotation(json);
  }

  return json;
};
