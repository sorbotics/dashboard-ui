import { act, render, screen } from '@testing-library/react';
import React from 'react';
import uPlot from 'uplot';

import { arrayToDataFrame } from '@grafana/data';
import { selectors } from '@grafana/e2e-selectors';
import { UPlotConfigBuilder } from '@grafana/ui';

import { AnnotationsPlugin } from './AnnotationsPlugin';

function setup() {
  const hooks: Record<string, Array<(u: uPlot) => void>> = {};
  const config = {
    addHook: (name: string, fn: (u: uPlot) => void) => {
      (hooks[name] ??= []).push(fn);
    },
  } as unknown as UPlotConfigBuilder;

  const ctx = {
    save: jest.fn(),
    restore: jest.fn(),
    beginPath: jest.fn(),
    closePath: jest.fn(),
    rect: jest.fn(),
    clip: jest.fn(),
    setLineDash: jest.fn(),
    moveTo: jest.fn(),
    lineTo: jest.fn(),
    stroke: jest.fn(),
    fill: jest.fn(),
  };

  const fire = (name: string) => hooks[name]?.forEach((fn) => fn(plot));
  const plot = {
    ctx,
    bbox: { left: 0, top: 0, width: 100, height: 100 },
    valToPos: (v: number) => v,
    redraw: jest.fn(() => fire('draw')),
  } as unknown as uPlot;

  return { config, ctx, plot, fire };
}

const annotations = [arrayToDataFrame([10, 20, 30].map((time) => ({ time, color: 'red', isRegion: false })))];

describe('AnnotationsPlugin', () => {
  it('renders markers and lines for annotations that arrive after the plot is initialized', () => {
    const { config, ctx, plot, fire } = setup();
    const { rerender } = render(<AnnotationsPlugin config={config} timeZone="utc" />);

    act(() => {
      fire('init');
      fire('draw');
    });
    expect(screen.queryAllByTestId(selectors.pages.Dashboard.Annotations.marker)).toHaveLength(0);

    rerender(<AnnotationsPlugin config={config} timeZone="utc" annotations={annotations} />);

    expect(screen.getAllByTestId(selectors.pages.Dashboard.Annotations.marker)).toHaveLength(3);
    expect(plot.redraw).toHaveBeenCalledTimes(1);
    expect(ctx.stroke).toHaveBeenCalledTimes(3);
  });

  it('does not redraw on rerender when annotations are unchanged', () => {
    const { config, plot, fire } = setup();
    const { rerender } = render(<AnnotationsPlugin config={config} timeZone="utc" />);
    act(() => fire('init'));

    rerender(<AnnotationsPlugin config={config} timeZone="utc" />);

    expect(plot.redraw).not.toHaveBeenCalled();
  });
});
