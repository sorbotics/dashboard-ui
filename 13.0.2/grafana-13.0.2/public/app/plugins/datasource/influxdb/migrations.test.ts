import { prepareAnnotation as optionalPrepareAnnotation } from './migrations';

// AnnotationSupport types prepareAnnotation as optional
const prepareAnnotation = optionalPrepareAnnotation!;

describe('influxdb prepareAnnotation', () => {
  const query = 'SELECT "CURRENT_outlier" FROM "flags" WHERE $timeFilter';

  it('migrates a legacy annotation that has a query but no target', () => {
    const result = prepareAnnotation({ name: 'Outliers', query, tagsColumn: '', textColumn: 'desc' });

    expect(result?.target).toMatchObject({ query, fromAnnotations: true, textColumn: 'desc', name: 'Outliers' });
  });

  it('migrates a legacy annotation whose target has no query', () => {
    const result = prepareAnnotation({ name: 'Outliers', query, target: { limit: 100, type: 'dashboard' } });

    expect(result?.target).toMatchObject({ query, fromAnnotations: true, limit: 100, type: 'dashboard' });
  });

  it('keeps a target that already has a query', () => {
    const target = { refId: 'Anno', query, fromAnnotations: true };

    expect(prepareAnnotation({ name: 'Outliers', query: 'old', target })?.target).toBe(target);
  });

  it('leaves the target undefined when there is nothing to migrate', () => {
    expect(prepareAnnotation({ name: 'New' })?.target).toBeUndefined();
  });
});
